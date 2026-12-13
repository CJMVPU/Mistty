import AppKit

extension NSEvent {
    func terminalButton(_ action: TerminalRuntime.Input.MouseState, _ button: TerminalRuntime.Input.MouseButton? = nil) -> TerminalRuntime.Input.MouseButtonEvent {
        .init(action: action, button: button ?? .init(fromNSEventButtonNumber: buttonNumber), mods: .init(nsFlags: modifierFlags))
    }

    /// Terminal coordinates start at the top left. An exit uses the off-grid sentinel.
    func terminalPosition(_ point: CGPoint?, height: CGFloat) -> TerminalRuntime.Input.MousePosEvent {
        .init(x: Double(point?.x ?? -1), y: Double(point.map { height - $0.y } ?? -1), mods: .init(nsFlags: modifierFlags))
    }

    var terminalScroll: TerminalRuntime.Input.MouseScrollEvent {
        let precision = hasPreciseScrollingDeltas
        let scale: CGFloat = precision ? 2 : 1
        return .init(x: scrollingDeltaX * scale, y: scrollingDeltaY * scale,
                     mods: .init(precision: precision, momentum: .init(momentumPhase)))
    }
}
