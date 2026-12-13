import Darwin

nonisolated extension PhysicalKeyCode {
    var baseScalar: UInt32 {
        switch self {
        case let code where (PhysicalKeyCode.a.rawValue...PhysicalKeyCode.z.rawValue).contains(code.rawValue): return rawValue - PhysicalKeyCode.a.rawValue + 97
        case let code where (PhysicalKeyCode.digit0.rawValue...PhysicalKeyCode.digit9.rawValue).contains(code.rawValue): return rawValue - PhysicalKeyCode.digit0.rawValue + 48
        case let code where (PhysicalKeyCode.numpad0.rawValue...PhysicalKeyCode.numpad9.rawValue).contains(code.rawValue): return rawValue - PhysicalKeyCode.numpad0.rawValue + 48
        case PhysicalKeyCode.semicolon: return 59
        case PhysicalKeyCode.space: return 32
        case PhysicalKeyCode.quote: return 39
        case PhysicalKeyCode.comma: return 44
        case PhysicalKeyCode.backquote: return 96
        case PhysicalKeyCode.period, PhysicalKeyCode.numpadDecimal: return 46
        case PhysicalKeyCode.slash, PhysicalKeyCode.numpadDivide: return 47
        case PhysicalKeyCode.minus, PhysicalKeyCode.numpadSubtract: return 45
        case PhysicalKeyCode.equal, PhysicalKeyCode.numpadEqual: return 61
        case PhysicalKeyCode.bracketLeft: return 91
        case PhysicalKeyCode.bracketRight: return 93
        case PhysicalKeyCode.backslash: return 92
        case PhysicalKeyCode.tab: return 9
        case PhysicalKeyCode.numpadMultiply: return 42
        case PhysicalKeyCode.numpadAdd: return 43
        default: return .max
        }
    }

    var modifier: Bool {
        switch self {
        case PhysicalKeyCode.controlLeft, PhysicalKeyCode.controlRight, PhysicalKeyCode.metaLeft, PhysicalKeyCode.metaRight,
             PhysicalKeyCode.shiftLeft, PhysicalKeyCode.shiftRight, PhysicalKeyCode.altLeft, PhysicalKeyCode.altRight: true
        default: false
        }
    }
}

extension TerminalRuntime.Surface {
    /// Key-table actions have priority. An unbound key borrows the layout text
    /// until encoding finishes. Only owned bytes may cross to the PTY worker.
    @MainActor func dispatchTerminalKey(_ key: InputKey, deferSequence: Bool = false) -> Bool {
        let context = callbackContext
        guard let channel = context.sessionGrid else { return false }
        let policy = context.inputPolicy
        let mods = UInt16(truncatingIfNeeded: key.mods.rawValue)
        var input = TerminalKeyInput()
        input.modifiers = mods
        input.consumed = UInt16(truncatingIfNeeded: key.consumed_mods.rawValue)
        input.key = key.physical_key.rawValue
        input.base = key.physical_key.baseScalar
        input.unshifted = key.unshifted_codepoint
        input.action = UInt8(key.action.rawValue)
        input.composing = key.composing
        if let text = key.text {
            input.text = .init(start: UnsafeRawPointer(text).assumingMemoryBound(to: UInt8.self), count: strlen(text))
        }
        let option = context.status.pointee.policy.option_as_alt
        input.optionAsAlt = option < 4 ? option : (mods & 4 != 0 && app.layoutUsesAlt() ? 1 : 0)
        let locked = channel.read(demand: true) {
            let grid = channel.grid
            input.terminalModes = grid.modes.pointee.values
            input.modifyOtherKeys = grid.state.pointee.flags & TerminalGridFlags.modifyOtherKeys != 0
            input.kittyFlags = grid.activeStorage.keyboard.pointee.current
            return policy.keyboardLock && grid.modes.pointee.enabled(.disableKeyboard)
        }
        if deferSequence {
            return input.withPacket { context.keys.pending.append(Array($0)) }
        }
        if locked { return true }
        if policy.hide && key.action == InputAction.press && !input.text.isEmpty { context.hidePointer() }
        if context.pointer.mods != mods & 15 || key.physical_key.modifier {
            _ = context.routePointer(.keyboard, mods: mods)
        }
        withUnsafePointer(to: key) { rememberSessionKey(context.status, $0) }
        guard input.withPacket({ bytes in
            if context.status.pointee.child_exited { requestClose(); return }
            sendBindingBytes(bytes)
        }) else { return false }
        if context.status.pointee.child_exited { return true }
        if !key.physical_key.modifier {
            context.withGrid(demand: true) { grid in
                if policy.clearOnTyping || key.physical_key == PhysicalKeyCode.escape {
                    if grid.activeStorage.selection.pointee.start != nil { _ = context.applySelection(nil, in: grid) }
                }
                if policy.followTyping { grid.textView().navigateViewport(.active, 0) }
                return true
            }
        }
        return true
    }

    @MainActor func sendBindingBytes(_ bytes: UnsafeBufferPointer<UInt8>) {
        guard let start = bytes.baseAddress, !bytes.isEmpty, !callbackContext.status.pointee.read_only else { return }
        callbackContext.workers?.io.enqueueWrite(count: bytes.count) { $0.initialize(from: start, count: bytes.count) }
    }
}
