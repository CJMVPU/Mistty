import Darwin
#if canImport(GhosttyKit)
import GhosttyKit
#endif

/// The queue retains only owned Swift values. No borrowed config pointer
/// survives the synchronous projection on the main actor.
nonisolated final class SessionIOConfiguration: Sendable {
    let grid: GridReload
    let dark: Bool
    let colorDepth: UInt8
    let writable: Bool
    let clipboardLimit: Int
    let scrollOnOutput: Bool
    let enquiry: [UInt8]

    init(_ defaults: ghostty_session_defaults_s, dark: Bool) {
        grid = GridReload(defaults.grid)
        self.dark = dark
        colorDepth = defaults.color_depth
        writable = defaults.policy.clipboard_write != 0
        clipboardLimit = defaults.clipboard_write_limit < 0 ? .max : defaults.clipboard_write_limit
        scrollOnOutput = defaults.scroll_on_output
        enquiry = Array(UnsafeBufferPointer(start: defaults.enquiry.bytes, count: defaults.enquiry.count))
    }
}

nonisolated struct SessionReportState {
    var geometry = ghostty_pane_geometry_s()
    var focusEvents = false
    var colorReports = false
    var visibilityReports = false
    var dark = false
}

nonisolated protocol SessionGridControls: Sendable {
    func apply(_ command: UnsafePointer<ghostty_io_command_s>)
    func resize(_ size: ghostty_pane_geometry_s, retry: Bool) -> Bool
    func reload(_ configuration: SessionIOConfiguration)
    func resetSynchronizedOutput()
    func reportState() -> SessionReportState
    func redraw()
}

nonisolated final class SessionIOCommands: @unchecked Sendable {
    static let stride = MemoryLayout<ghostty_io_command_s>.stride

    private let grid: any SessionGridControls
    private var linefeed = false
    private var size: ghostty_pane_geometry_s?
    private var retries = 0

    init(grid: any SessionGridControls) { self.grid = grid }

    func discard(_ mailbox: SessionMailbox) {
        var count = mailbox.take(into: mailbox.delivery, limit: SessionMailbox.batchSize)
        while count > 0 {
            for item in batch(mailbox, count) { item.discardPayload() }
            count = mailbox.take(into: mailbox.delivery, limit: SessionMailbox.batchSize)
        }
    }

    private func batch(_ mailbox: SessionMailbox, _ count: Int) -> UnsafeBufferPointer<ghostty_io_command_s> {
        .init(start: mailbox.delivery.assumingMemoryBound(to: ghostty_io_command_s.self), count: count)
    }

    func drain(_ mailbox: SessionMailbox, worker: SessionWorker) {
        if mailbox.isClosed {
            worker.runtime?.stopWrites()
            discard(mailbox)
            return
        }
        let count = mailbox.take(into: mailbox.delivery, limit: SessionMailbox.batchSize)
        let commands = batch(mailbox, count)
        for index in commands.indices { run(commands.baseAddress!.advanced(by: index), worker: worker) }
        if count > 0 { grid.redraw() }
    }

    private func run(_ address: UnsafePointer<ghostty_io_command_s>, worker: SessionWorker) {
        let command = address.pointee
        switch command.kind {
        case GHOSTTY_IO_WRITE_SMALL:
            withUnsafeBytes(of: command.payload.small) {
                _ = worker.runtime?.writer?.submitCopy(.init(rebasing: $0.prefix(Int(command.flags))), linefeed: linefeed)
            }
        case GHOSTTY_IO_WRITE_STABLE, GHOSTTY_IO_WRITE_ALLOC:
            write(command, worker: worker)
        case GHOSTTY_IO_LINEFEED_MODE:
            linefeed = command.flags != 0
        case GHOSTTY_IO_START_SYNCHRONIZED_OUTPUT:
            worker.schedule(.synchronizedOutput, milliseconds: 1000, reset: true)
        case GHOSTTY_IO_CHANGE_CONFIG:
            grid.reload(Unmanaged<SessionIOConfiguration>.fromOpaque(command.payload.configuration!).takeRetainedValue())
        case GHOSTTY_IO_RESIZE:
            size = command.payload.size
            retries = 2
            worker.schedule(.resize, milliseconds: 25, reset: false)
        case GHOSTTY_IO_FOCUSED, GHOSTTY_IO_COLOR_SCHEME_REPORT, GHOSTTY_IO_VISIBILITY_REPORT, GHOSTTY_IO_SIZE_REPORT:
            report(command, worker: worker)
        case GHOSTTY_IO_CRASH:
            fatalError("Requested I/O thread crash")
        default:
            grid.apply(address)
        }
    }

    private func report(_ command: ghostty_io_command_s, worker: SessionWorker) {
        defer { if command.kind == GHOSTTY_IO_FOCUSED { worker.focus(command.flags != 0) } }
        let state = grid.reportState()
        let fixed: TerminalFixedReport
        switch command.kind {
        case GHOSTTY_IO_FOCUSED:
            let focused = command.flags != 0
            guard state.focusEvents else { return }
            fixed = focused ? .focusGained : .focusLost
        case GHOSTTY_IO_VISIBILITY_REPORT:
            guard command.flags & 2 != 0 || state.visibilityReports else { return }
            fixed = command.flags & 1 != 0 ? .visible : .hidden
        case GHOSTTY_IO_COLOR_SCHEME_REPORT:
            guard command.flags != 0 || state.colorReports else { return }
            fixed = state.dark ? .colorDark : .colorLight
        default:
            withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 64) { bytes in
                let size = state.geometry
                let count = encodeTerminalSizeReport(command.flags, size.grid.rows, size.grid.columns,
                                                     size.cell.width, size.cell.height, bytes.baseAddress!)
                _ = worker.runtime?.writer?.submitCopy(.init(start: bytes.baseAddress, count: count), linefeed: false)
            }
            return
        }
        let text = fixed.text
        worker.runtime?.writer?.submitBorrowed(.init(start: text.utf8Start, count: text.utf8CodeUnitCount))
    }

    private func write(_ command: ghostty_io_command_s, worker: SessionWorker) {
        let buffer = command.payload.buffer
        let bytes = UnsafeRawBufferPointer(start: buffer.bytes, count: buffer.count)
        guard let writer = worker.runtime?.writer, !bytes.isEmpty else {
            command.discardPayload()
            return
        }
        // Only expand when mode 20 actually changes these bytes. A stable or
        // owned paste can otherwise go straight to the descriptor.
        let shortOwned = command.kind == GHOSTTY_IO_WRITE_ALLOC && bytes.count <= SessionWriter.inlineCapacity
        if shortOwned || (linefeed && memchr(bytes.baseAddress!, 13, bytes.count) != nil) {
            writer.submitCopy(bytes, linefeed: linefeed)
            command.discardPayload()
        } else if command.kind == GHOSTTY_IO_WRITE_ALLOC {
            writer.submitOwned(bytes)
        } else {
            writer.submitBorrowed(bytes)
        }
    }

    func timer(_ event: SessionWorker.Event, worker: SessionWorker) -> Bool {
        switch event {
        case .synchronizedOutput:
            grid.resetSynchronizedOutput()
        case .resize:
            guard !worker.failed, let size else { return true }
            if grid.resize(size, retry: retries > 0) {
                self.size = nil
            } else {
                retries -= 1
                worker.schedule(.resize, milliseconds: 25, reset: false)
            }
        default: return false
        }
        return true
    }
}

nonisolated extension ghostty_io_command_s {
    /// The ring owns short writes inline. An allocated write transfers to the
    /// consumer only after a successful push, including after a grid lock yield.
    static func write(count: Int, fill: (UnsafeMutablePointer<UInt8>) -> Void) -> Self? {
        guard count > 0 else { return nil }
        var command = Self()
        if count <= MemoryLayout.size(ofValue: command.payload.small) {
            command.kind = GHOSTTY_IO_WRITE_SMALL
            command.flags = UInt8(count)
            withUnsafeMutableBytes(of: &command.payload.small) { fill($0.bindMemory(to: UInt8.self).baseAddress!) }
        } else {
            guard let buffer = malloc(count)?.assumingMemoryBound(to: UInt8.self) else { return nil }
            fill(buffer)
            command.kind = GHOSTTY_IO_WRITE_ALLOC
            command.payload.buffer.bytes = buffer
            command.payload.buffer.count = count
        }
        return command
    }

    func discardPayload() {
        if kind == GHOSTTY_IO_CHANGE_CONFIG { Unmanaged<SessionIOConfiguration>.fromOpaque(payload.configuration!).release() }
        if kind == GHOSTTY_IO_WRITE_ALLOC { free(payload.buffer.bytes) }
    }
}

extension SessionWorker {
    /// Native paste data enters the same FIFO as parser controls and key events.
    @discardableResult func enqueueWrite(count: Int, fill: (UnsafeMutablePointer<UInt8>) -> Void) -> Bool {
        guard let mailbox, var command = ghostty_io_command_s.write(count: count, fill: fill) else { return false }
        return enqueue(&command, mailbox: mailbox, cost: UInt(count))
    }

    enum Navigation {
        case clearHistory, top, bottom, lines(Int), prompt(Int)
    }

    func enqueueNavigation(_ action: Navigation) -> Bool {
        guard let mailbox else { return false }
        var command = ghostty_io_command_s()
        command.kind = GHOSTTY_IO_SCROLL_VIEWPORT
        switch action {
        case .clearHistory:
            command.kind = GHOSTTY_IO_CLEAR_SCREEN
            command.flags = 1
        case .top: command.flags = 0
        case .bottom: command.flags = 1
        case .lines(let delta):
            command.flags = 2
            command.payload.offset = delta
        case .prompt(let delta):
            command.kind = GHOSTTY_IO_JUMP_TO_PROMPT
            command.payload.offset = delta
        }
        return enqueue(&command, mailbox: mailbox, cost: 0)
    }

    enum Report { case focus(Bool), visibility(Bool), appearance }

    func enqueueResize(_ size: ghostty_pane_geometry_s) -> Bool {
        guard let mailbox else { return false }
        var command = ghostty_io_command_s()
        command.kind = GHOSTTY_IO_RESIZE
        command.payload.size = size
        return enqueue(&command, mailbox: mailbox, cost: 0)
    }

    func enqueueCrash() -> Bool {
        guard let mailbox else { return false }
        var command = ghostty_io_command_s()
        command.kind = GHOSTTY_IO_CRASH
        return enqueue(&command, mailbox: mailbox, cost: 0)
    }

    func enqueueReport(_ report: Report) {
        guard let mailbox else { return }
        var command = ghostty_io_command_s()
        switch report {
        case .focus(let focused):
            command.kind = GHOSTTY_IO_FOCUSED
            command.flags = focused ? 1 : 0
        case .visibility(let visible):
            command.kind = GHOSTTY_IO_VISIBILITY_REPORT
            command.flags = visible ? 1 : 0
        case .appearance:
            command.kind = GHOSTTY_IO_COLOR_SCHEME_REPORT
        }
        _ = enqueue(&command, mailbox: mailbox, cost: 0)
    }

    func enqueueConfiguration(_ configuration: SessionIOConfiguration) -> Bool {
        guard let mailbox else { return false }
        var command = ghostty_io_command_s()
        command.kind = GHOSTTY_IO_CHANGE_CONFIG
        command.payload.configuration = Unmanaged.passRetained(configuration).toOpaque()
        return enqueue(&command, mailbox: mailbox, cost: 0)
    }

    private func enqueue(_ command: inout ghostty_io_command_s, mailbox: SessionMailbox, cost: UInt) -> Bool {
        if !mailbox.push(&command, cost: cost, wait: false) {
            notify()
            if !mailbox.push(&command, cost: cost, wait: true) {
                command.discardPayload()
                return false
            }
        }
        notify()
        return true
    }
}

nonisolated func finishTerminalOutput(revision: UnsafeMutablePointer<UInt64>, pending: UnsafeMutablePointer<Bool>) -> Bool {
    revision.pointee &+= 1
    let wake = pending.pointee
    pending.pointee = false
    return wake
}
