import Foundation

/// Owns the stable session identity and core resource across window and split moves.
@MainActor final class TerminalSession {
    enum State {
        case uninitialized
        case running(Ghostty.Surface)
        case failed
        case released
    }

    private let pty = SessionPTY()
    nonisolated let id: UUID
    private(set) var state: State = .uninitialized

    init(id: UUID) {
        self.id = id
    }

    var surface: Ghostty.Surface? {
        guard case let .running(surface) = state else { return nil }
        return surface
    }

    var foregroundPID: Int? { surface == nil ? nil : pty.foregroundPID }
    var ttyName: String? { surface == nil ? nil : pty.name }

    func start(_ create: (SessionPTY) -> Ghostty.Surface?) {
        guard case .uninitialized = state else { preconditionFailure("Session already started") }
        state = create(pty).map(State.running) ?? .failed
    }

    func release() {
        surface?.detachView()
        state = .released
    }

    isolated deinit {
        release()
    }
}
