import Foundation

nonisolated struct SessionFailure: Equatable, Sendable {
    let kind: SessionFaultKind
    let errorCode: String

    init(errorCode: String) {
        self.errorCode = errorCode
        switch errorCode {
        case "InputNotFound", "InputFailed": kind = .inputFailed
        case "OpenptyFailed": kind = .ptyUnavailable
        default: kind = .ioFailed
        }
    }

    init(_ failure: SessionRuntime.StartupError) {
        switch failure {
        case .invalid: self.init(errorCode: "ProcessNotStarted")
        case .inputMissing: self.init(errorCode: "InputNotFound")
        case .inputFailed: self.init(errorCode: "InputFailed")
        case .openPTY: self.init(errorCode: "OpenptyFailed")
        case .forkFailed: self.init(errorCode: "SystemResources")
        case .nonblocking: self.init(errorCode: "PtyNonblockingFailed")
        }
    }

    var explanation: String { kind.explanation(codeFirst: false) }

    var fallbackText: String {
        "Terminal IO failed: \(errorCode)\r\n\r\n" + kind.explanation(codeFirst: true) +
            "\r\n\r\nClose this terminal and open a new one after correcting the problem."
    }
}

nonisolated enum SessionFaultKind: Sendable {
    case ptyUnavailable, inputFailed, ioFailed

    func explanation(codeFirst: Bool) -> String {
        switch self {
        case .ptyUnavailable:
            "No terminal devices are available. Close unused terminal sessions and try again."
        case .inputFailed:
            "A configured input file could not be opened, read, or sent to the terminal. Check the input setting and file permissions."
        case .ioFailed:
            "The terminal IO could not start or continue. Check available system resources and the error code " + (codeFirst ? "above." : "below.")
        }
    }
}

nonisolated enum SessionExitNotice {
    static let normal = "Process exited. Press any key to close the terminal."
}

/// Quick exits keep the surface open even when the process returned success.
/// The same classification drives both the native banner and the terminal fallback.
nonisolated func sessionExitPlan(
    _ runtime: UInt64, _ threshold: Duration, _ wait: Bool
) -> (abnormal: Bool, close: Bool) {
    let abnormal = Duration.milliseconds(runtime) <= threshold
    return (abnormal, !abnormal && !wait)
}

nonisolated func sessionShouldConfirm(_ readOnly: Bool, _ finished: Bool, _ always: Bool,
                                      _ checkPrompt: Bool, atPrompt: () -> Bool) -> Bool {
    readOnly || (!finished && (always || (checkPrompt && !atPrompt())))
}

nonisolated struct AppEventDetail {
    private enum Value {
        case empty
        case shape(ActionMouseShape)
        case progress(ActionProgressReport)
        case notice(SessionNotice?)
        case color(ActionColorChange)
    }
    private var value: Value = .empty
    init() {}

    init(shape: ActionMouseShape) { value = .shape(shape) }
    var shape: ActionMouseShape {
        get { if case let .shape(item) = value { return item }; return .init() }
        set { value = .shape(newValue) }
    }

    init(progress: ActionProgressReport) { value = .progress(progress) }
    var progress: ActionProgressReport {
        get { if case let .progress(item) = value { return item }; return .init() }
        set { value = .progress(newValue) }
    }

    init(notice: SessionNotice?) { value = .notice(notice) }
    var notice: SessionNotice! {
        get { if case let .notice(item) = value { return item }; return nil }
        set { value = .notice(newValue) }
    }

    init(color: ActionColorChange) { value = .color(color) }
    var color: ActionColorChange {
        get { if case let .color(item) = value { return item }; return .init() }
        set { value = .color(newValue) }
    }
}

nonisolated struct AppEvent {
    var session_id: UInt64 = 0
    var kind: AppEventKind = .init()
    var detail: AppEventDetail = .init()
}

/// The App owns this queue for as long as any producer can reach its runtime.
nonisolated final class AppEventMailbox: @unchecked Sendable {
    private let lock = NSLock()
    private var queue: SessionMailbox<AppEvent>?
    @MainActor private var draining = false

    func push(_ event: AppEvent, timeout: UInt64, cancellation: UnsafePointer<Bool>?) -> Int {
        lock.lock()
        if queue == nil { queue = SessionMailbox() }
        let current = queue
        lock.unlock()
        return current?.pushCount(event, cost: 0, timeout: timeout, cancellation: cancellation) ?? 0
    }

    func cancel(_ flag: UnsafeMutablePointer<Bool>) {
        lock.lock()
        if let queue { queue.cancel(flag) } else { flag.pointee = true }
        lock.unlock()
    }

    private var current: SessionMailbox<AppEvent>? {
        lock.lock()
        defer { lock.unlock() }
        return queue
    }

    var pending: Int { current?.pending ?? 0 }

    @MainActor func drain(_ deliver: (AppEvent) -> Bool) -> Bool {
        guard !draining, let queue = current else { return false }
        draining = true
        defer { draining = false }
        let budget = min(MailboxLimits.batchSize, queue.pending)
        for _ in 0..<budget {
            let more = queue.withBatch(limit: 1) { batch in
                guard let event = batch.first else { return false }
                return deliver(event)
            }
            if !more { break }
        }
        return queue.pending > 0
    }

    deinit { current?.close() }
}

/// Variable data is copied before the parser can reuse its OSC capture.
nonisolated final class SessionNotice {
    enum Content {
        case commandStarted, commandEnded(UInt8)
        case kittyClipboard(KittyClipboard)
        case readSelection(Clipboard)
        case writeSelection(Clipboard, [UInt8])
        case title([UInt8])
        case directory([UInt8])
        case notification([UInt8], [UInt8])
    }
    let content: Content

    init(_ content: Content) { self.content = content }

}

/// The session joins the reader before releasing its cancellation flag.
nonisolated struct SessionEvents {
    let destination: AppEventMailbox
    let sessionID: UInt64
    let cancellation: UnsafePointer<Bool>
    var clipboardGrants = KittyClipboardPermissions()
    let wake: @Sendable () -> Void
    #if MISTTY_TEST_NATIVE
    var capture: SessionCapture?
    #endif

    func post(_ content: SessionNotice.Content, publication: SessionGrid) {
        var event = AppEvent(session_id: sessionID, kind: AppEventKind.notice, detail: .init())
        event.detail.notice = SessionNotice(content)
        enqueue(event, publication: publication)
    }

    func color(_ slot: UInt16, rgb: UInt32, publication: SessionGrid) {
        let kind: ActionColorKind
        switch slot {
        case 0...255: kind = .init(rawValue: Int32(slot))
        case 522: kind = ActionColorKind.foreground
        case 523: kind = ActionColorKind.background
        case 524: kind = ActionColorKind.cursor
        default: return
        }
        var event = AppEvent(session_id: sessionID, kind: AppEventKind.color, detail: .init())
        event.detail.color = .init(kind: kind, r: UInt8(truncatingIfNeeded: rgb), g: UInt8(truncatingIfNeeded: rgb >> 8),
                                   b: UInt8(truncatingIfNeeded: rgb >> 16))
        enqueue(event, publication: publication)
    }

    func progress(_ state: ActionProgressReportState, percent: Int8, publication: SessionGrid) {
        var event = AppEvent(session_id: sessionID, kind: AppEventKind.progress, detail: .init())
        event.detail.progress = .init(state: state, progress: percent)
        enqueue(event, publication: publication)
    }

    func send(_ kind: AppEventKind, shape: ActionMouseShape = ActionMouseShape.text,
              publication: SessionGrid) {
        var event = AppEvent(session_id: sessionID, kind: kind, detail: .init())
        if kind == AppEventKind.mouseShape { event.detail.shape = shape }
        if kind == AppEventKind.progress { event.detail.progress = .init(state: ActionProgressReportState.remove, progress: -1) }
        enqueue(event, publication: publication)
    }

    private func enqueue(_ event: AppEvent, publication: SessionGrid) {
        #if MISTTY_TEST_NATIVE
        if let capture {
            capture.receive(event)
            return
        }
        #endif
        guard destination.push(event, timeout: 0, cancellation: cancellation) == 0 else {
            wake()
            return
        }
        wake()
        _ = publication.lock.unlocked {
            destination.push(event, timeout: .max, cancellation: cancellation)
        }
        wake()
    }
}
