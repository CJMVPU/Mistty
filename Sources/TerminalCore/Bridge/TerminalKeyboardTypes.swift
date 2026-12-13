public nonisolated func mappedKeyModifiers(_ mappings: borrowing ConfigKeyRemaps, _ mods: UInt16) -> UInt16 {
    for index in 0..<mappings.count {
        let source = mappings.sources[index], keys = source & 0xf
        if mods & keys == keys, ((mods ^ source) >> 6) & keys == 0 {
            return mods & ~source | mappings.targets[index]
        }
    }
    return mods
}

// Key text belongs to the host input event. Only scalar fields survive it.
public nonisolated func rememberSessionKey(_ state: UnsafeMutablePointer<SessionStatus>,
                                           _ event: UnsafePointer<InputKey>) {
    var key = event.pointee
    key.text = nil
    if key.action == InputAction.release {
        guard state.pointee.has_pressed_key else { return }
        if key.physical_key == state.pointee.pressed_key.physical_key { key.physical_key = PhysicalKeyCode.unidentified }
    }
    state.pointee.has_pressed_key = key.physical_key != PhysicalKeyCode.unidentified || key.mods.rawValue != 0
    state.pointee.pressed_key = key
}
