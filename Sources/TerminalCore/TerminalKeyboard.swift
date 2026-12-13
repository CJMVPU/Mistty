import Darwin

private nonisolated enum TerminalKeyAction: UInt8 {
    case release, press, repeated

    var reportEvent: UInt8 {
        switch self {
        case .release: 3
        case .press: 1
        case .repeated: 2
        }
    }
}

private nonisolated struct TerminalKeyboardEvent {
    let id: UInt32
    let key: PhysicalKey?
    let base: UInt32? // US-layout scalar of the physical key
    let unshifted: UInt32
    let action: TerminalKeyAction
    let mods: UInt16
    let binding: UInt16 // modifiers after text input consumed its share
    let rightOption: Bool
    let composing: Bool
    let text: UnsafeBufferPointer<UInt8>

    private var plainControl: Bool { text.count == 1 && (text[0] < 32 || text[0] == 127) }

    private func emitText(to emit: (UnsafePointer<UInt8>, Int) -> Bool) -> Bool {
        guard !text.isEmpty, let start = text.baseAddress else { return true }
        return emit(start, text.count)
    }

    func legacy(modes: UInt8, option: UInt8, emit: (UnsafePointer<UInt8>, Int) -> Bool) -> Bool {
        guard action != .release && !composing else { return true }
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 32) { buffer in
            let output = buffer.baseAddress!
            let raw = mods & 15
            let count = encodeTerminalFunctionKey(id, raw, modes, output)
            if count > 0 {
                let committed = !text.isEmpty && !plainControl
                if committed && key == .backspace { return true }
                if !(committed && (key == .enter || key == .escape)) { return emit(output, count) }
            }
            if modes & 4 != 0 {
                let length = encodeModifiedKey(text.baseAddress, text.count, raw, option, rightOption, output)
                if length > 0 { return emit(output, length) }
            }
            let control = terminalControlKey(base ?? .max, text.baseAddress, text.count, unshifted, raw)
            if control >= 0 {
                var packet = TerminalReportWriter(bytes: buffer)
                if binding & 4 != 0 { packet.append(27) }
                packet.append(UInt8(control))
                return emit(output, packet.count)
            }
            if raw & 2 != 0 && !text.isEmpty {
                let length = encodeFixtermsKey(text.baseAddress, text.count, raw, unshifted, output)
                if length > 0 { return emit(output, length) }
            }
            if binding & 4 != 0 && modes & 16 != 0 {
                let status = encodeTerminalOptionPrefix(option, rightOption, text.baseAddress, text.count,
                                                       unshifted, emit)
                if status != 0 { return status > 0 }
            }
            return raw & 8 != 0 || emitText(to: emit)
        }
    }

    private var printable: Bool {
        guard let valid = try? UTF8Span(validating: text.span) else { return false }
        var iterator = valid.makeUnicodeScalarIterator()
        while let scalar = iterator.next() {
            if scalar.value < 32 || scalar.value == 127 { return false }
        }
        return true
    }

    private func alternates(for code: UInt32) -> (shifted: UInt32?, base: UInt32?) {
        guard code >= 32, code != 127, let valid = try? UTF8Span(validating: text.span) else { return (nil, nil) }
        var scalars = valid.makeUnicodeScalarIterator()
        guard let first = scalars.next()?.value else { return (nil, base == code ? nil : base) }
        let shifted = mods & 1 != 0 && first != code ? first : nil
        let alternate = base != code && base != first && scalars.next() == nil ? base : nil
        return (shifted, alternate)
    }

    func kitty(flags: UInt8, option: UInt8, emit: (UnsafePointer<UInt8>, Int) -> Bool) -> Bool {
        let events = flags & 2 != 0
        let all = flags & 8 != 0
        let simple = key == .enter || key == .backspace || key == .tab
        if action == .release && (!events || (simple && !all)) { return true }
        let functional = key.flatMap { KittyFunctionalKey.entries[$0] }
        if composing {
            guard functional?.modifier == true else { return true }
        } else {
            if !text.isEmpty && !plainControl && (key == .enter || key == .backspace) {
                return key == .backspace || emitText(to: emit)
            }
            if !all && binding == 0 {
                if simple {
                    var byte: UInt8 = key == .enter ? 13 : (key == .tab ? 9 : 127)
                    return emit(&byte, 1)
                }
                if !text.isEmpty && action != .release && printable { return emitText(to: emit) }
            }
        }
        let code = functional?.code ?? unshifted
        guard code > 0 else { return action == .release || emitText(to: emit) }
        if functional?.modifier == true && !all { return true }
        let alternatives = flags & 4 != 0 ? alternates(for: code) : (shifted: nil, base: nil)
        let keyModifiers = UInt8(wireModifiers(mods & 15) | ((mods & 48) << 2))
        let report = KittyKeyReport(key: code, shifted: alternatives.shifted, base: alternatives.base,
                                   final: functional?.final ?? UInt8(ascii: "u"), modifiers: keyModifiers,
                                   event: events ? action.reportEvent : 0)
        let blocksText = mods & 10 != 0 || (mods & 4 != 0 && optionActsAsAlt(option, right: rightOption))
        let associated = flags & 16 != 0 && report.event != 3 && !blocksText
        return report.encode(text: associated ? text : .init(start: nil, count: 0)) { emit($0, $1) }
    }
}

private nonisolated enum KeyboardModeMask {
    static let values = (cursor: TerminalMode.cursorKeys.mask, keypad: TerminalMode.keypadKeys.mask,
                         ignoreKeypad: TerminalMode.ignoreKeypadWithNumlock.mask, backarrow: TerminalMode.backarrowKeyMode.mask,
                         escapePrefix: TerminalMode.altEscPrefix.mask)
}

/// The layout text belongs to the input event. Only owned bytes leave withPacket.
nonisolated struct TerminalKeyInput {
    var terminalModes: UInt64 = 0
    var key: UInt32 = 0
    var base: UInt32 = .max
    var unshifted: UInt32 = 0
    var modifiers: UInt16 = 0
    var consumed: UInt16 = 0
    var action: UInt8 = 0
    var optionAsAlt: UInt8 = 0
    var kittyFlags: UInt8 = 0
    var composing = false
    var modifyOtherKeys = false
    var text = UnsafeBufferPointer<UInt8>(start: nil, count: 0)

    func encode(emit: (UnsafePointer<UInt8>, Int) -> Bool) -> Bool {
        guard let action = TerminalKeyAction(rawValue: action) else { return true }
        let binding = modifiers & (text.isEmpty ? .max : ~consumed) & 15
        let event = TerminalKeyboardEvent(id: key, key: PhysicalKey(protocolID: key),
                                         base: base == .max ? nil : base, unshifted: unshifted,
                                         action: action, mods: modifiers, binding: binding,
                                         rightOption: modifiers & (1 << 8) != 0, composing: composing,
                                         text: text)
        if kittyFlags != 0 {
            return event.kitty(flags: kittyFlags, option: optionAsAlt, emit: emit)
        }
        let masks = KeyboardModeMask.values
        let register = terminalModes
        var modes: UInt8 = register & masks.cursor != 0 ? 1 : 0
        if register & (masks.keypad | masks.ignoreKeypad) == masks.keypad { modes |= 2 }
        if modifyOtherKeys { modes |= 4 }
        if register & masks.backarrow != 0 { modes |= 8 }
        if register & masks.escapePrefix != 0 { modes |= 16 }
        return event.legacy(modes: modes, option: optionAsAlt, emit: emit)
    }

    func withPacket(_ consume: (UnsafeBufferPointer<UInt8>) -> Void) -> Bool {
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 128) { inline in
            var bytes = inline.baseAddress!
            var capacity = inline.count
            var used = 0
            var heap: UnsafeMutableRawPointer?
            defer { free(heap) }
            let encoded = encode { source, count in
                guard count <= Int.max - used else { return false }
                let needed = used + count
                if needed > capacity {
                    capacity = max(needed, capacity <= Int.max / 2 ? capacity * 2 : needed)
                    let first = heap == nil
                    guard let grown = realloc(heap, capacity) else { return false }
                    if first { memcpy(grown, bytes, used) }
                    heap = grown
                    bytes = grown.assumingMemoryBound(to: UInt8.self)
                }
                (bytes + used).initialize(from: source, count: count)
                used = needed
                return true
            }
            guard encoded, used > 0 else { return false }
            consume(.init(start: bytes, count: used))
            return true
        }
    }
}
