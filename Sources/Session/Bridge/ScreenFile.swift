import Darwin
import Foundation

/// Own the private directory until a consumer accepts the exported path.
@MainActor enum SessionScreenFile {
    enum Action: UInt8 { case copy, paste, open }

    static func write(_ region: TerminalGrid.ExportRegion, format: TerminalCopyFormat, grid: SessionGrid,
                      consume: (URL) -> Bool) -> Bool {
        let parent = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        let directory = parent.appendingPathComponent(UUID().uuidString, isDirectory: true)
        guard mkdir(directory.path, 0o700) == 0 else { return false }
        var accepted = false
        defer { if !accepted { try? FileManager.default.removeItem(at: directory) } }
        let name: String = switch region {
        case .screen: "screen"
        case .history: "history"
        case .selection: "selection"
        }
        let file = directory.appendingPathComponent(name).appendingPathExtension(format == .html ? "html" : "txt")
        let descriptor = Darwin.open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return false }
        let complete = grid.read { grid.grid.export(region, format: format, descriptor: descriptor) != nil }
        guard Darwin.close(descriptor) == 0, complete else { return false }
        accepted = consume(file)
        return accepted
    }
}

@MainActor
func exportSessionFile(_ context: TerminalRuntime.SurfaceCallbackContext, _ region: TerminalGrid.ExportRegion,
                       _ format: UInt8, _ action: UInt8) -> Bool {
    guard let grid = context.sessionGrid, let view = context.view,
          let format = TerminalCopyFormat(rawValue: Int(format)), format != .mixed,
          let action = SessionScreenFile.Action(rawValue: action) else { return false }
    // Preserve the binding's no-op when there is no history or selection.
    if region != .screen {
        let present = grid.read {
            let text = grid.grid.textView()
            if region == .selection { return text.selection.start != nil }
            return !text.alternate && text.grid.pointee.total_rows > Int(text.grid.pointee.rows)
        }
        if !present { return true }
    }
    return SessionScreenFile.write(region, format: format, grid: grid) { file in
        switch action {
        case .copy:
            TerminalRuntime.App.publishCopy([.init(mime: "text/plain", data: Data(file.path.utf8))], to: .clipboard, in: view)
            return true
        case .open:
            return TerminalRuntime.App.openExport(file, text: format != .html)
        case .paste:
            guard !context.status.pointee.read_only, let worker = context.workers?.io else { return false }
            var path = file.path
            return path.withUTF8 { bytes in
                worker.enqueueWrite(count: bytes.count) { $0.initialize(from: bytes.baseAddress!, count: bytes.count) }
            }
        }
    }
}
