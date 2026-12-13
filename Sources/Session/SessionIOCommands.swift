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
    func apply(_ command: SessionWorker.Navigation)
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

/// The queue owns each message. Small writes never allocate a separate buffer.
nonisolated enum SessionIOCommand: Sendable {
    typealias Small = InlineArray<38, UInt8>

    enum Report: Sendable {
        case focus(Bool)
        case visibility(Bool, force: Bool)
        case appearance(force: Bool)
        case size(UInt8)
    }

    case writeSmall(Small, length: UInt8)
    case writeBuffer(OwnedIOBuffer)
    case linefeed(Bool)
    case startSynchronizedOutput
    case reload(SessionIOConfiguration)
    case resize(PaneGeometry)
    case report(Report)
    case navigate(SessionWorker.Navigation)
    case crash

    var byteCost: UInt {
        switch self {
        case .writeSmall(_, let count): UInt(count)
        case .writeBuffer(let buffer): UInt(buffer.count)
        default: 0
        }
    }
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
        switch command {
        case .writeSmall(let bytes, let length):
            withUnsafeBytes(of: bytes) {
                _ = worker.runtime?.writer?.submitCopy(.init(rebasing: $0.prefix(Int(length))), linefeed: linefeed)
            }
        case .writeBuffer(let buffer): write(buffer, worker: worker)
        case .linefeed(let enabled): linefeed = enabled
        case .startSynchronizedOutput:
            worker.schedule(.synchronizedOutput, milliseconds: 1000, reset: true)
        case .reload(let configuration): grid.reload(configuration)
        case .resize(let geometry):
            size = geometry
            retries = 2
            worker.schedule(.resize, milliseconds: 25, reset: false)
        case .report(let request): report(request, worker: worker)
        case .navigate(let action): grid.apply(action)
        case .crash: fatalError("Requested I/O thread crash")
        }
    }

    private func report(_ request: SessionIOCommand.Report, worker: SessionWorker) {
        defer { if case .focus(let focused) = request { worker.focus(focused) } }
        let state = grid.reportState()
        let fixed: TerminalFixedReport
        switch request {
        case .focus(let focused):
            guard state.focusEvents else { return }
            fixed = focused ? .focusGained : .focusLost
        case .visibility(let visible, let force):
            guard force || state.visibilityReports else { return }
            fixed = visible ? .visible : .hidden
        case .appearance(let force):
            guard force || state.colorReports else { return }
            fixed = state.dark ? .colorDark : .colorLight
        case .size(let format):
            withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 64) { bytes in
                let size = state.geometry
                let count = encodeTerminalSizeReport(format, size.grid.rows, size.grid.columns,
                                                     size.cell.width, size.cell.height, bytes.baseAddress!)
                _ = worker.runtime?.writer?.submitCopy(.init(start: bytes.baseAddress, count: count), linefeed: false)
            }
            return
        }
        let text = fixed.text
        worker.runtime?.writer?.submitBorrowed(.init(start: text.utf8Start, count: text.utf8CodeUnitCount))
    }

    private func write(_ buffer: OwnedIOBuffer, worker: SessionWorker) {
        guard let writer = worker.runtime?.writer else { return }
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
        if count <= MemoryLayout<Small>.size {
            var bytes = Small(repeating: 0)
            withUnsafeMutableBytes(of: &bytes) { fill($0.bindMemory(to: UInt8.self).baseAddress!) }
            return .writeSmall(bytes, length: UInt8(count))
        }
        guard let buffer = OwnedIOBuffer(count: count, fill: fill) else { return nil }
        return .writeBuffer(buffer)
    }
}

extension SessionWorker {
    /// Native paste data enters the same FIFO as parser controls and key events.
    @discardableResult func enqueueWrite(count: Int, fill: (UnsafeMutablePointer<UInt8>) -> Void) -> Bool {
        guard let mailbox, let command = SessionIOCommand.write(count: count, fill: fill) else { return false }
        return enqueue(command, mailbox: mailbox)
    }

    enum Navigation: Sendable {
        case clearHistory, top, bottom, lines(Int), prompt(Int)
    }

    func enqueueNavigation(_ action: Navigation) -> Bool {
        guard let mailbox else { return false }
        return enqueue(.navigate(action), mailbox: mailbox)
    }

    enum Report { case focus(Bool), visibility(Bool), appearance }

    func enqueueResize(_ size: PaneGeometry) -> Bool {
        guard let mailbox else { return false }
        return enqueue(.resize(size), mailbox: mailbox)
    }

    func enqueueCrash() -> Bool {
        guard let mailbox else { return false }
        return enqueue(.crash, mailbox: mailbox)
    }

    func enqueueReport(_ report: Report) {
        guard let mailbox else { return }
        let request: SessionIOCommand.Report = switch report {
        case .focus(let focused): .focus(focused)
        case .visibility(let visible): .visibility(visible, force: false)
        case .appearance: .appearance(force: false)
        }
        _ = enqueue(.report(request), mailbox: mailbox)
    }

    func enqueueConfiguration(_ configuration: SessionIOConfiguration) -> Bool {
        guard let mailbox else { return false }
        return enqueue(.reload(configuration), mailbox: mailbox)
    }

    private func enqueue(_ command: SessionIOCommand, mailbox: SessionMailbox<SessionIOCommand>) -> Bool {
        let cost = command.byteCost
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

nonisolated func finishTerminalOutput(revision: inout UInt64, pending: inout Bool) -> Bool {
    revision &+= 1
    let wake = pending
    pending = false
    return wake
}
