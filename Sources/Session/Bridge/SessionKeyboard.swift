import Darwin

nonisolated extension PhysicalKey {
    var baseScalar: UInt32 {
        switch self {
        case let code where (PhysicalKey.a.protocolID...PhysicalKey.z.protocolID).contains(code.protocolID): return protocolID - PhysicalKey.a.protocolID + 97
        case let code where (PhysicalKey.digit0.protocolID...PhysicalKey.digit9.protocolID).contains(code.protocolID): return protocolID - PhysicalKey.digit0.protocolID + 48
        case let code where (PhysicalKey.numpad0.protocolID...PhysicalKey.numpad9.protocolID).contains(code.protocolID): return protocolID - PhysicalKey.numpad0.protocolID + 48
        case PhysicalKey.semicolon: return 59
        case PhysicalKey.space: return 32
        case PhysicalKey.quote: return 39
        case PhysicalKey.comma: return 44
        case PhysicalKey.backquote: return 96
        case PhysicalKey.period, PhysicalKey.numpadDecimal: return 46
        case PhysicalKey.slash, PhysicalKey.numpadDivide: return 47
        case PhysicalKey.minus, PhysicalKey.numpadSubtract: return 45
        case PhysicalKey.equal, PhysicalKey.numpadEqual: return 61
        case PhysicalKey.bracketLeft: return 91
        case PhysicalKey.bracketRight: return 93
        case PhysicalKey.backslash: return 92
        case PhysicalKey.tab: return 9
        case PhysicalKey.numpadMultiply: return 42
        case PhysicalKey.numpadAdd: return 43
        default: return .max
        }
    }

    var modifier: Bool {
        switch self {
        case PhysicalKey.controlLeft, PhysicalKey.controlRight, PhysicalKey.metaLeft, PhysicalKey.metaRight,
             PhysicalKey.shiftLeft, PhysicalKey.shiftRight, PhysicalKey.altLeft, PhysicalKey.altRight: true
        default: false
        }
    }
}

extension TerminalRuntime.Surface {
    /// Key-table actions have priority. An unbound key borrows the layout text
    /// until encoding finishes. Only owned bytes may cross to the PTY worker.
    @MainActor func dispatchTerminalKey(_ key: InputKey, deferSequence: Bool = false) -> Bool {
        key.withText { dispatchTerminalKey(key, text: $0, deferSequence: deferSequence) }
    }

    @MainActor private func dispatchTerminalKey(_ key: InputKey, text: UnsafeBufferPointer<UInt8>, deferSequence: Bool) -> Bool {
        let context = callbackContext
        guard let channel = context.sessionGrid else { return false }
        let policy = context.inputPolicy
        let mods = UInt16(truncatingIfNeeded: key.mods.rawValue)
        var input = TerminalKeyInput()
        input.modifiers = mods
        input.consumed = UInt16(truncatingIfNeeded: key.consumed_mods.rawValue)
        input.key = key.protocolID
        input.base = key.physicalKey?.baseScalar ?? .max
        input.unshifted = key.unshifted_codepoint
        input.action = key.action.encoded
        input.composing = key.composing
        input.text = text
        let option = context.status.policy.option_as_alt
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
        if context.pointer.mods != mods & 15 || key.physicalKey?.modifier == true {
            _ = context.routePointer(.keyboard, mods: mods)
        }
        context.status.remember(key)
        guard input.withPacket({ bytes in
            if context.status.child_exited { requestClose(); return }
            sendBindingBytes(bytes)
        }) else { return false }
        if context.status.child_exited { return true }
        if key.physicalKey?.modifier != true {
            context.withGrid(demand: true) { grid in
                if policy.clearOnTyping || key.physicalKey == PhysicalKey.escape {
                    if grid.activeStorage.selection.pointee.start != nil { _ = context.applySelection(nil, in: grid) }
                }
                if policy.followTyping { grid.textView().navigateViewport(.active, 0) }
                return true
            }
        }
        return true
    }

    @MainActor func sendBindingBytes(_ bytes: UnsafeBufferPointer<UInt8>) {
        guard let start = bytes.baseAddress, !bytes.isEmpty, !callbackContext.status.read_only else { return }
        callbackContext.workers?.io.enqueueWrite(count: bytes.count) { $0.initialize(from: start, count: bytes.count) }
    }
}
