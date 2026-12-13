@MainActor final class SessionStatus {
    var layout: PaneLayout = .init()
    var session_id: UInt64 = 0
    var initial_session: Bool = false
    var core_started: Bool = false
    var focused: Bool = false
    var visible: Bool = false
    var dark: Bool = false
    var child_exited: Bool = false
    var faulted: Bool = false
    var read_only: Bool = false
    var policy: SessionPolicy = .init()
    var selection_scroll_active: Bool = false
    var pressed_key: InputKey = .init()
    var has_pressed_key: Bool = false
    var pressed_buttons: UInt16 = 0
    var pointer_x: Float = 0
    var pointer_y: Float = 0

    /// Do not retain committed text while waiting for a release event.
    func remember(_ event: InputKey) {
        var key = event
        key.text = nil
        if key.action == InputAction.release {
            guard has_pressed_key else { return }
            if key.physicalKey == pressed_key.physicalKey { key.physicalKey = nil }
        }
        has_pressed_key = key.physicalKey != nil || key.mods.rawValue != 0
        pressed_key = key
    }
}
