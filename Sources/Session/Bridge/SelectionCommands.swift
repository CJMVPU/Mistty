import Foundation

struct SessionSelectionCopy {
    let contents: [TerminalRuntime.ClipboardContent]
    let destination: SessionSelectionPolicy.Destination

    init?(grid: TerminalGrid, policy: SessionSelectionPolicy, format: TerminalCopyFormat, automatic: Bool) {
        destination = automatic ? policy.destination : .clipboard
        guard destination != .none else { return nil }
        let mixed = format == .mixed
        func item(_ type: TerminalCopyFormat) -> TerminalRuntime.ClipboardContent? {
            guard let data = grid.export(.selection, format: type, rules: policy.rules, mixed: mixed) else { return nil }
            return .init(mime: type == .html ? "text/html" : "text/plain", data: data)
        }
        if mixed {
            guard let plain = item(.plain), let html = item(.html) else { return nil }
            contents = [plain, html]
        } else {
            guard let value = item(format) else { return nil }
            contents = [value]
        }
    }

    @MainActor func publish(in view: TerminalRuntime.SurfaceView) {
        TerminalRuntime.App.publishCopy(contents, to: destination, in: view)
    }
}

extension TerminalRuntime.SurfaceCallbackContext {
    func copySelection(_ format: TerminalCopyFormat) -> Bool {
        guard let view, let channel = sessionGrid else { return false }
        let policy = selectionPolicy
        let result = channel.read(demand: policy.clearAfterCopy) { () -> SessionSelectionCopy? in
            guard let copy = SessionSelectionCopy(grid: channel.grid, policy: policy, format: format, automatic: false) else { return nil }
            if policy.clearAfterCopy { channel.grid.clearCopiedSelection() }
            return copy
        }
        guard let result else { return false }
        if policy.clearAfterCopy {
            view.selectionDidChange()
            wakeRenderer()
        }
        result.publish(in: view)
        return true
    }

    func selectAll() -> Bool {
        guard let channel = sessionGrid else { return false }
        var copy: SessionSelectionCopy?
        let change = channel.read(demand: true) {
            let result = channel.grid.selectAllContent()
            if result != .failed && selectionPolicy.destination != .none {
                copy = SessionSelectionCopy(grid: channel.grid, policy: selectionPolicy, format: .mixed, automatic: true)
            }
            return result
        }
        guard change != .failed else { return false }
        if change == .changed {
            view?.selectionDidChange()
            wakeRenderer()
        }
        if let view { copy?.publish(in: view) }
        return true
    }

    /// The native pointer callback already holds the session lock. Snapshot
    /// before the right click clears its pins and touch AppKit only on return.
    func capturePointerCopy(automatic: Bool) -> Bool {
        if automatic && selectionPolicy.destination == .none { return true }
        guard let channel = sessionGrid else { return false }
        pointerCopy = SessionSelectionCopy(grid: channel.grid, policy: selectionPolicy, format: .mixed, automatic: automatic)
        return pointerCopy != nil
    }

    func flushPointerEffects() {
        let reply = promptReply
        promptReply = nil
        if let reply, !reply.isEmpty, !status.pointee.read_only {
            reply.withUnsafeBufferPointer { bytes in
                _ = workers?.io.enqueueWrite(count: bytes.count) { $0.initialize(from: bytes.baseAddress!, count: bytes.count) }
            }
        }
        let copy = pointerCopy
        pointerCopy = nil
        if let view { copy?.publish(in: view) }
    }
}
