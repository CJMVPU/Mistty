import Darwin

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

    init(_ defaults: SessionDefaults, dark: Bool) {
        grid = GridReload(defaults.grid)
        self.dark = dark
        colorDepth = defaults.color_depth
        writable = defaults.policy.clipboard_write != 0
        clipboardLimit = defaults.clipboard_write_limit < 0 ? .max : defaults.clipboard_write_limit
        scrollOnOutput = defaults.scroll_on_output
        enquiry = defaults.enquiry
    }
}

nonisolated struct SessionReportState {
    var geometry = PaneGeometry()
    var focusEvents = false
    var colorReports = false
    var visibilityReports = false
    var dark = false
}

nonisolated protocol SessionGridControls: Sendable {
    func apply(_ command: SessionIOCommand)
    func resize(_ size: PaneGeometry, retry: Bool) -> Bool
    func reload(_ configuration: SessionIOConfiguration)
    func resetSynchronizedOutput()
    func reportState() -> SessionReportState
    func redraw()
}

/// Filled once before publication. The command and writer share the same
/// immutable allocation, including during cancellation and partial writes.
nonisolated final class OwnedIOBuffer: @unchecked Sendable {
    let bytes: UnsafePointer<UInt8>
    let count: Int

    init?(count: Int, fill: (UnsafeMutablePointer<UInt8>) -> Void) {
        guard let memory = malloc(count) else { return nil }
        let buffer = memory.bindMemory(to: UInt8.self, capacity: count)
        fill(buffer)
        bytes = UnsafePointer(buffer)
        self.count = count
    }

    deinit { free(UnsafeMutableRawPointer(mutating: bytes)) }
}

nonisolated struct SessionIOCommandPayload {
    private enum Value {
        case empty
        case small(InlineArray<38, UInt8>)
        case buffer(OwnedIOBuffer)
        case configuration(SessionIOConfiguration?)
        case offset(Int)
        case size(PaneGeometry)
    }
    private var value: Value = .empty
    init() {}

    init(small: InlineArray<38, UInt8>) { value = .small(small) }
    var small: InlineArray<38, UInt8> {
        get { if case let .small(item) = value { return item }; return .init(repeating: 0) }
        set { value = .small(newValue) }
    }

    init(buffer: OwnedIOBuffer) { value = .buffer(buffer) }
    var buffer: OwnedIOBuffer! {
        get { if case let .buffer(item) = value { return item }; return nil }
        set { value = .buffer(newValue) }
    }

    init(configuration: SessionIOConfiguration?) { value = .configuration(configuration) }
    var configuration: SessionIOConfiguration! {
        get { if case let .configuration(item) = value { return item }; return nil }
        set { value = .configuration(newValue) }
    }

    init(offset: Int) { value = .offset(offset) }
    var offset: Int {
        get { if case let .offset(item) = value { return item }; return 0 }
        set { value = .offset(newValue) }
    }

    init(size: PaneGeometry) { value = .size(size) }
    var size: PaneGeometry {
        get { if case let .size(item) = value { return item }; return .init() }
        set { value = .size(newValue) }
    }
}

nonisolated struct SessionIOCommand {
    var kind: SessionIOOperation = .init()
    var flags: UInt8 = 0
    var payload: SessionIOCommandPayload = .init()
}

nonisolated final class SessionIOCommands: @unchecked Sendable {
    private let grid: any SessionGridControls
    private var linefeed = false
    private var size: PaneGeometry?
    private var retries = 0

    init(grid: any SessionGridControls) { self.grid = grid }

    func discard(_ mailbox: SessionMailbox<SessionIOCommand>) {
        while mailbox.withBatch({ !$0.isEmpty }) {}
    }

    func drain(_ mailbox: SessionMailbox<SessionIOCommand>, worker: SessionWorker) {
        if mailbox.isClosed {
            worker.runtime?.stopWrites()
            discard(mailbox)
            return
        }
        mailbox.withBatch { commands in
            for command in commands { run(command, worker: worker) }
            if !commands.isEmpty { grid.redraw() }
        }
    }

    private func run(_ command: SessionIOCommand, worker: SessionWorker) {
        switch command.kind {
        case SessionIOOperation.writeSmall:
            withUnsafeBytes(of: command.payload.small) {
                _ = worker.runtime?.writer?.submitCopy(.init(rebasing: $0.prefix(Int(command.flags))), linefeed: linefeed)
            }
        case SessionIOOperation.writeAlloc:
            write(command, worker: worker)
        case SessionIOOperation.linefeedMode:
            linefeed = command.flags != 0
        case SessionIOOperation.startSynchronizedOutput:
            worker.schedule(.synchronizedOutput, milliseconds: 1000, reset: true)
        case SessionIOOperation.changeConfig:
            grid.reload(command.payload.configuration!)
        case SessionIOOperation.resize:
            size = command.payload.size
            retries = 2
            worker.schedule(.resize, milliseconds: 25, reset: false)
        case SessionIOOperation.focused, SessionIOOperation.colorSchemeReport, SessionIOOperation.visibilityReport, SessionIOOperation.sizeReport:
            report(command, worker: worker)
        case SessionIOOperation.crash:
            fatalError("Requested I/O thread crash")
        default:
            grid.apply(command)
        }
    }

    private func report(_ command: SessionIOCommand, worker: SessionWorker) {
        defer { if command.kind == SessionIOOperation.focused { worker.focus(command.flags != 0) } }
        let state = grid.reportState()
        let fixed: TerminalFixedReport
        switch command.kind {
        case SessionIOOperation.focused:
            let focused = command.flags != 0
            guard state.focusEvents else { return }
            fixed = focused ? .focusGained : .focusLost
        case SessionIOOperation.visibilityReport:
            guard command.flags & 2 != 0 || state.visibilityReports else { return }
            fixed = command.flags & 1 != 0 ? .visible : .hidden
        case SessionIOOperation.colorSchemeReport:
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

    private func write(_ command: SessionIOCommand, worker: SessionWorker) {
        guard let writer = worker.runtime?.writer, let buffer = command.payload.buffer else { return }
        let bytes = UnsafeRawBufferPointer(start: buffer.bytes, count: buffer.count)
        if bytes.count <= SessionWriter.inlineCapacity || (linefeed && memchr(bytes.baseAddress!, 13, bytes.count) != nil) {
            writer.submitCopy(bytes, linefeed: linefeed)
        } else {
            writer.submitOwned(buffer)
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

nonisolated extension SessionIOCommand {
    /// The ring owns short writes inline. An allocated write transfers to the
    /// consumer only after a successful push, including after a grid lock yield.
    static func write(count: Int, fill: (UnsafeMutablePointer<UInt8>) -> Void) -> Self? {
        guard count > 0 else { return nil }
        var command = Self()
        if count <= MemoryLayout.size(ofValue: command.payload.small) {
            command.kind = SessionIOOperation.writeSmall
            command.flags = UInt8(count)
            withUnsafeMutableBytes(of: &command.payload.small) { fill($0.bindMemory(to: UInt8.self).baseAddress!) }
        } else {
            guard let buffer = OwnedIOBuffer(count: count, fill: fill) else { return nil }
            command.kind = SessionIOOperation.writeAlloc
            command.payload.buffer = buffer
        }
        return command
    }
}

extension SessionWorker {
    /// Native paste data enters the same FIFO as parser controls and key events.
    @discardableResult func enqueueWrite(count: Int, fill: (UnsafeMutablePointer<UInt8>) -> Void) -> Bool {
        guard let mailbox, let command = SessionIOCommand.write(count: count, fill: fill) else { return false }
        return enqueue(command, mailbox: mailbox, cost: UInt(count))
    }

    enum Navigation {
        case clearHistory, top, bottom, lines(Int), prompt(Int)
    }

    func enqueueNavigation(_ action: Navigation) -> Bool {
        guard let mailbox else { return false }
        var command = SessionIOCommand()
        command.kind = SessionIOOperation.scrollViewport
        switch action {
        case .clearHistory:
            command.kind = SessionIOOperation.clearScreen
            command.flags = 1
        case .top: command.flags = 0
        case .bottom: command.flags = 1
        case .lines(let delta):
            command.flags = 2
            command.payload.offset = delta
        case .prompt(let delta):
            command.kind = SessionIOOperation.jumpToPrompt
            command.payload.offset = delta
        }
        return enqueue(command, mailbox: mailbox, cost: 0)
    }

    enum Report { case focus(Bool), visibility(Bool), appearance }

    func enqueueResize(_ size: PaneGeometry) -> Bool {
        guard let mailbox else { return false }
        var command = SessionIOCommand()
        command.kind = SessionIOOperation.resize
        command.payload.size = size
        return enqueue(command, mailbox: mailbox, cost: 0)
    }

    func enqueueCrash() -> Bool {
        guard let mailbox else { return false }
        var command = SessionIOCommand()
        command.kind = SessionIOOperation.crash
        return enqueue(command, mailbox: mailbox, cost: 0)
    }

    func enqueueReport(_ report: Report) {
        guard let mailbox else { return }
        var command = SessionIOCommand()
        switch report {
        case .focus(let focused):
            command.kind = SessionIOOperation.focused
            command.flags = focused ? 1 : 0
        case .visibility(let visible):
            command.kind = SessionIOOperation.visibilityReport
            command.flags = visible ? 1 : 0
        case .appearance:
            command.kind = SessionIOOperation.colorSchemeReport
        }
        _ = enqueue(command, mailbox: mailbox, cost: 0)
    }

    func enqueueConfiguration(_ configuration: SessionIOConfiguration) -> Bool {
        guard let mailbox else { return false }
        var command = SessionIOCommand()
        command.kind = SessionIOOperation.changeConfig
        command.payload.configuration = configuration
        return enqueue(command, mailbox: mailbox, cost: 0)
    }

    private func enqueue(_ command: SessionIOCommand, mailbox: SessionMailbox<SessionIOCommand>, cost: UInt) -> Bool {
        if !mailbox.push(command, cost: cost, wait: false) {
            notify()
            if !mailbox.push(command, cost: cost, wait: true) {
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
