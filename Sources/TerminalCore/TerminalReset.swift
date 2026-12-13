// RIS restores the configured defaults and keeps the current grid size.
// The view controls visibility and the session controls scrollback policy.
nonisolated extension TerminalGrid {
    static func reset(_ state: UnsafeMutablePointer<NativeTerminalGrid>, lifetime: UnsafePointer<ActiveCursorAccess>) {
        state.pointee.scroll_state.epoch &+= 1
        state.pointee.scroll_state.viewport_fraction = 0
        state.pointee.accessibility_revision &+= 1
        let registry = state.pointer(to: \.screens)!
        registry.pointee.select(alternate: false)
        registry.pointee.removeAlternate(lifetime)
        let primary = lifetime.reset(registry.pointee.primary).cursor

        let modes = state.pointer(to: \.modes)!
        var resetModes = TerminalModes(modes.pointee)
        _ = resetModes.update(.reset, mask: 0, enabled: false)
        modes.pointee = resetModes.storage
        state.pointee.buffers.reset()
        state.pointee.geometry.resetMargins()
        state.pointee.password_input = false
        state.pointee.flags &= TerminalGridFlags.visible | TerminalGridFlags.pullScrollback
        state.pointee.flags |= TerminalGridFlags.focused | TerminalGridFlags.clear
        state.pointee.previous_scalar = .max
        state.pointee.status_display = 0
        state.pointer(to: \.cursor)!.pointee.update(.select, value: 0, cursor: primary, modes: modes)
    }
}
