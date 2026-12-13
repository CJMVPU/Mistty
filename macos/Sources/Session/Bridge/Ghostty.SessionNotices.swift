import Foundation
import GhosttyKit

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

/// The App owns this queue for as long as any producer can reach its runtime.
nonisolated final class AppEventMailbox: @unchecked Sendable {
    private let lock = NSLock()
    private var queue: SessionMailbox?
    @MainActor private var draining = false

    func push(_ event: ghostty_app_event_s, timeout: UInt64, cancellation: UnsafePointer<Bool>?) -> Int {
        lock.lock()
        if queue == nil { queue = SessionMailbox(stride: MemoryLayout<ghostty_app_event_s>.stride) }
        let current = queue
        lock.unlock()
        return withUnsafePointer(to: event) {
            current?.pushCount($0, cost: 0, timeout: timeout, cancellation: cancellation) ?? 0
        }
    }

    fileprivate func cancel(_ flag: UnsafeMutablePointer<Bool>) {
        lock.lock()
        if let queue { queue.cancel(flag) } else { flag.pointee = true }
        lock.unlock()
    }

    private var current: SessionMailbox? {
        lock.lock()
        defer { lock.unlock() }
        return queue
    }

    var pending: Int { current?.pending ?? 0 }

    @MainActor func drain(_ deliver: (ghostty_app_event_s) -> Bool) -> Bool {
        guard !draining, let queue = current else { return false }
        draining = true
        defer { draining = false }
        let budget = min(SessionMailbox.batchSize, queue.pending)
        for _ in 0..<budget {
            guard queue.take(into: queue.delivery, limit: 1) > 0 else { break }
            let event = queue.delivery.load(as: ghostty_app_event_s.self)
            defer { SessionNotice.release(event) }
            if !deliver(event) { break }
        }
        return queue.pending > 0
    }

    deinit {
        guard let queue = current else { return }
        queue.close()
        while queue.take(into: queue.delivery, limit: 1) > 0 {
            SessionNotice.release(queue.delivery.load(as: ghostty_app_event_s.self))
        }
    }
}

nonisolated func cancelAppEvents(_ mailbox: UnsafeMutableRawPointer, _ cancellation: UnsafeMutablePointer<Bool>) {
    Unmanaged<AppEventMailbox>.fromOpaque(mailbox).takeUnretainedValue().cancel(cancellation)
}

/// Variable data is copied before the parser can reuse its OSC capture.
/// Queue admission transfers one retain, even if the session later closes.
nonisolated final class SessionNotice {
    enum Content {
        case commandStarted, commandEnded(UInt8)
        case kittyClipboard(KittyClipboard)
        case readSelection(ghostty_clipboard_e)
        case writeSelection(ghostty_clipboard_e, [UInt8])
        case title([UInt8])
        case directory([UInt8])
        case notification([UInt8], [UInt8])
    }
    let content: Content

    init(_ content: Content) { self.content = content }

    static func release(_ event: ghostty_app_event_s) {
        if event.kind == GHOSTTY_APP_EVENT_NOTICE {
            Unmanaged<SessionNotice>.fromOpaque(event.detail.notice).release()
        }
    }
}

/// The session joins the reader before releasing its cancellation flag.
nonisolated struct SessionEvents {
    let destination: AppEventMailbox
    let sessionID: UInt64
    let cancellation: UnsafePointer<Bool>
    var clipboardGrants = KittyClipboardPermissions()
    let wake: @Sendable () -> Void
    #if CGHOSTTY_TEST_NATIVE
    var capture: SessionCapture?
    #endif

    func post(_ content: SessionNotice.Content, publication: SessionGrid) {
        var event = ghostty_app_event_s(session_id: sessionID, kind: GHOSTTY_APP_EVENT_NOTICE, detail: .init())
        event.detail.notice = Unmanaged.passRetained(SessionNotice(content)).toOpaque()
        enqueue(event, publication: publication)
    }

    func color(_ slot: UInt16, rgb: UInt32, publication: SessionGrid) {
        let kind: ghostty_action_color_kind_e
        switch slot {
        case 0...255: kind = .init(rawValue: Int32(slot))
        case 522: kind = GHOSTTY_ACTION_COLOR_KIND_FOREGROUND
        case 523: kind = GHOSTTY_ACTION_COLOR_KIND_BACKGROUND
        case 524: kind = GHOSTTY_ACTION_COLOR_KIND_CURSOR
        default: return
        }
        var event = ghostty_app_event_s(session_id: sessionID, kind: GHOSTTY_APP_EVENT_COLOR, detail: .init())
        event.detail.color = .init(kind: kind, r: UInt8(truncatingIfNeeded: rgb), g: UInt8(truncatingIfNeeded: rgb >> 8),
                                   b: UInt8(truncatingIfNeeded: rgb >> 16))
        enqueue(event, publication: publication)
    }

    func progress(_ state: ghostty_action_progress_report_state_e, percent: Int8, publication: SessionGrid) {
        var event = ghostty_app_event_s(session_id: sessionID, kind: GHOSTTY_APP_EVENT_PROGRESS, detail: .init())
        event.detail.progress = .init(state: state, progress: percent)
        enqueue(event, publication: publication)
    }

    func send(_ kind: ghostty_app_event_kind_e, shape: ghostty_action_mouse_shape_e = GHOSTTY_MOUSE_SHAPE_TEXT,
              publication: SessionGrid) {
        var event = ghostty_app_event_s(session_id: sessionID, kind: kind, detail: .init())
        if kind == GHOSTTY_APP_EVENT_MOUSE_SHAPE { event.detail.shape = shape }
        if kind == GHOSTTY_APP_EVENT_PROGRESS { event.detail.progress = .init(state: GHOSTTY_PROGRESS_STATE_REMOVE, progress: -1) }
        enqueue(event, publication: publication)
    }

    private func enqueue(_ event: ghostty_app_event_s, publication: SessionGrid) {
        #if CGHOSTTY_TEST_NATIVE
        if let capture {
            capture.receive(event)
            SessionNotice.release(event)
            return
        }
        #endif
        guard destination.push(event, timeout: 0, cancellation: cancellation) == 0 else {
            wake()
            return
        }
        wake()
        let accepted = publication.lock.unlocked {
            destination.push(event, timeout: .max, cancellation: cancellation)
        }
        if accepted == 0 { SessionNotice.release(event) }
        wake()
    }
}
