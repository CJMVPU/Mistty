import Darwin
import Foundation

/// Each replacement owns its bytes independently of the configuration generation.
nonisolated struct TerminalCopyRules {
    struct Replacement {
        let scalar: Int32
        let text: NSData
    }
    var ranges: [UInt32] = []
    var replacements: [Replacement] = []
    var trim = false
}

nonisolated enum TerminalCopyFormat: Int { case plain, vt, html, mixed }

nonisolated extension TerminalGrid {
    enum ExportRegion: UInt8 { case screen, history, selection }

    /// The session holds the grid lock while resolving the range and streaming
    /// its pages. Pinned positions never escape this call.
    func export(_ region: ExportRegion, format: TerminalCopyFormat, rules: TerminalCopyRules = .init(),
                mixed: Bool = false, descriptor: Int32? = nil) -> Data? {
        let view = textView()
        let read = SurfaceTextRead(view: view)
        guard format != .mixed, var bounds = read.bounds(region == .selection ? .selection : .screen) else { return nil }
        if region == .history {
            let grid = view.grid.pointee
            let dimensions = view.pages.reader.pointee.dimensions
            guard !view.alternate, grid.total_rows > Int(grid.rows),
                  let end = PagePosition.locate(edge: grid.pages.last!, distance: UInt(grid.rows) + 1,
                                                fromEnd: true, dimensions: dimensions) else { return nil }
            bounds.end = end
            bounds.end.x = UInt16(PageDimensions(end.node!, offset: dimensions).columns - 1)
        }

        var output = TerminalExportOutput(descriptor: descriptor, replacements: rules.replacements)
        var sink = ExportSink()
        sink.format = UInt8(format.rawValue)
        sink.palette = UnsafePointer(colors)
        func rgb(_ color: TerminalDynamicColor) -> UInt32 {
            if mixed { return 0x1000000 }
            return color.override_rgb == .max ? color.default_rgb : color.override_rgb
        }
        sink.foreground = rgb(state.pointee.colors.foreground)
        sink.background = rgb(state.pointee.colors.background)
        let options = PageTextOptions(columns: 0, rows: 0, rectangle: bounds.rectangle, unwrap: true, trim: rules.trim)
        let success = withUnsafeMutablePointer(to: &output) { destination in
            rules.ranges.withUnsafeBufferPointer { ranges in
                sink.context = UnsafeMutableRawPointer(destination)
                sink.ranges = ranges.baseAddress
                sink.rangeCount = ranges.count / 2
                sink.write = { context, bytes, _, count in
                    context!.assumingMemoryBound(to: TerminalExportOutput.self).pointee.append(bytes!, count: count)
                }
                sink.replacement = { context, index, value, count in
                    let item = context!.assumingMemoryBound(to: TerminalExportOutput.self).pointee.replacements[index]
                    if item.scalar >= 0 {
                        value!.pointee = UInt32(item.scalar)
                        return nil
                    }
                    count!.pointee = item.text.length - 1
                    return item.text.bytes.assumingMemoryBound(to: UInt8.self)
                }
                return view.pages.format(from: bounds.start, through: bounds.end, options: options, to: sink)
            }
        }
        return success ? output.data : nil
    }

    enum SelectionChange { case unchanged, changed, failed }

    func selectAllContent() -> SelectionChange {
        let view = textView()
        guard let bounds = SurfaceTextRead(view: view).bounds(.screen) else { return .unchanged }
        let span = ScreenContentSelection.all(in: view, from: bounds.start, through: bounds.end)
        guard let span else { return .unchanged }
        return installSelection(.init(start: span.start, end: span.end, rectangle: false))
    }

    func installSelection(_ span: GestureRange?) -> SelectionChange {
        let view = textView()
        guard let span else {
            guard view.selection.start != nil else { return .unchanged }
            clearCopiedSelection()
            return .changed
        }
        func matches(_ slot: PinSlot?, _ position: PagePosition) -> Bool {
            guard let existing = slot?.pointee.coordinates else { return false }
            return existing.node == position.node && existing.x == position.x && existing.y == position.y
        }
        if view.selection.rectangle == span.rectangle && matches(view.selection.start, span.start) && matches(view.selection.end, span.end) {
            return .unchanged
        }
        let store = view.grid.pointer(to: \.tracked_pins)!
        let screen = activeStorage
        guard screen.selection.pointee.track(from: span.start, to: span.end, in: store, rectangle: span.rectangle, create: {
            TrackedPins.create(store, screen.page_allocator)
        }) else { return .failed }
        screen.dirty.pointee |= 1
        return .changed
    }

    func clearCopiedSelection() {
        let screen = activeStorage
        screen.selection.pointee.replace(with: .init(), in: &screen.grid.grid.pointee.tracked_pins)
        screen.dirty.pointee |= 1
    }
}

private nonisolated struct TerminalExportOutput {
    let descriptor: Int32?
    let replacements: [TerminalCopyRules.Replacement]
    var data = Data()

    mutating func append(_ bytes: UnsafePointer<UInt8>, count: Int) -> Bool {
        guard let descriptor else {
            data.append(bytes, count: count)
            return true
        }
        var offset = 0
        while offset < count {
            let written = Darwin.write(descriptor, bytes + offset, count - offset)
            if written < 0 && errno == EINTR { continue }
            guard written > 0 else { return false }
            offset += written
        }
        return true
    }
}
