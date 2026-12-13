/// Resolve the legacy C0 encoding of a control chord. A negative result lets
/// the keyboard encoder continue with CSI-u, including Ctrl-I and Ctrl-M.
public nonisolated func terminalControlKey(
    _ logical: UInt32, _ text: UnsafePointer<UInt8>?, _ count: Int, _ unshifted: UInt32, _ bindingMods: UInt16
) -> Int32 {
    // The binding mask uses Shift, Control, Option and Command in bits 0...3.
    // Option prefixes the resulting byte separately.
    let shift: UInt16 = 1
    let control: UInt16 = 2
    let option: UInt16 = 4
    var modifiers = bindingMods & ~option
    guard modifiers & control != 0 else { return -1 }

    var byte: UInt8
    if count == 1, let text {
        byte = text.pointee
    } else {
        // Use the physical US-layout equivalent for a plain Control chord on
        // non-Latin layouts when the composed text has multiple bytes.
        guard modifiers == control, let fallback = UInt8(exactly: logical) else { return -1 }
        byte = fallback
    }
    let uppercase = (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
    if !uppercase && byte != UInt8(ascii: "@") { modifiers &= ~shift }
    guard modifiers == control else { return -1 }
    if uppercase && unshifted != 0, let original = UInt8(exactly: unshifted) { byte = original }

    switch byte {
    case UInt8(ascii: " "), UInt8(ascii: "2"), UInt8(ascii: "@"): return 0
    case UInt8(ascii: "/"), UInt8(ascii: "7"), UInt8(ascii: "_"): return 31
    case UInt8(ascii: "0"), UInt8(ascii: "1"), UInt8(ascii: "9"): return Int32(byte)
    case UInt8(ascii: "3"): return 27
    case UInt8(ascii: "4"), UInt8(ascii: "\\"): return 28
    case UInt8(ascii: "5"), UInt8(ascii: "]"): return 29
    case UInt8(ascii: "6"), UInt8(ascii: "^"), UInt8(ascii: "~"): return 30
    case UInt8(ascii: "8"), UInt8(ascii: "?"): return 127
    case UInt8(ascii: "i"), UInt8(ascii: "m"): return -1
    case UInt8(ascii: "a")...UInt8(ascii: "z"): return Int32(byte - UInt8(ascii: "a")) + 1
    default: return -1
    }
}

// Option-as-Alt preserves a single translated byte (including shifted ASCII).
// For multi-byte text the unshifted scalar takes precedence when available.
// Returns 0 to continue normal key encoding, 1 on success, or -1 on I/O failure.
nonisolated func encodeTerminalOptionPrefix(
    _ setting: UInt8, _ right: Bool, _ text: UnsafePointer<UInt8>?, _ count: Int, _ unshifted: UInt32,
    _ emit: (UnsafePointer<UInt8>, Int) -> Bool
) -> Int32 {
    guard optionActsAsAlt(setting, right: right) else { return 0 }
    var escape: UInt8 = 0x1B
    if count != 1 && unshifted > 0 {
        guard let scalar = Unicode.Scalar(unshifted) else { return 0 }
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 5) { buffer in
            var reply = TerminalReportWriter(bytes: buffer)
            reply.append(escape)
            reply.scalar(scalar)
            return emit(buffer.baseAddress!, reply.count) ? 1 : -1
        }
    }
    guard count > 0, let text else { return 0 }
    return emit(&escape, 1) && emit(text, count) ? 1 : -1
}

nonisolated func optionActsAsAlt(_ setting: UInt8, right: Bool) -> Bool {
    setting == 1 || (setting == 2 && !right) || (setting == 3 && right)
}

private nonisolated func singleKeyScalar(_ text: UnsafePointer<UInt8>?, count: Int) -> UInt32? {
    guard (1...4).contains(count), let text else { return nil }
    let bytes = UnsafeBufferPointer(start: text, count: count)
    guard let valid = try? UTF8Span(validating: bytes.span) else { return nil }
    var scalars = valid.makeUnicodeScalarIterator()
    let first = scalars.next()
    return scalars.next() == nil ? first?.value : nil
}

// xterm, fixterms and Kitty assign Alt to bit 1 and Control to bit 2, in
// contrast to the native input flags. The wire parameter adds one to the mask.
nonisolated func wireModifiers(_ native: UInt16) -> UInt16 {
    (native & 9) | ((native & 2) << 1) | ((native & 4) >> 1)
}

nonisolated func encodeModifiedKey(
    _ text: UnsafePointer<UInt8>?, _ count: Int, _ binding: UInt16, _ option: UInt8, _ right: Bool,
    _ output: UnsafeMutablePointer<UInt8>
) -> Int {
    guard let scalar = singleKeyScalar(text, count: count) else { return 0 }
    let mods = wireModifiers(optionActsAsAlt(option, right: right) ? binding : binding & ~4)
    guard mods != 0, (0x40...0x7F).contains(scalar) || mods != 1 || scalar == 32 else { return 0 }
    var reply = TerminalReportWriter(bytes: .init(start: output, count: 32))
    reply.beginCSI()
    reply.decimal(27)
    reply.parameter(Int64(mods + 1))
    reply.parameter(Int64(scalar))
    reply.append(UInt8(ascii: "~"))
    return reply.count
}

public nonisolated func encodeFixtermsKey(
    _ text: UnsafePointer<UInt8>?, _ count: Int, _ binding: UInt16, _ unshifted: UInt32,
    _ output: UnsafeMutablePointer<UInt8>
) -> Int {
    guard var scalar = singleKeyScalar(text, count: count), binding & 2 != 0 else { return 0 }
    var mods = wireModifiers(binding) & 7
    if mods & 1 != 0 && (65...90).contains(scalar) { scalar += 32 }
    if scalar != unshifted { mods &= ~1 }
    var reply = TerminalReportWriter(bytes: .init(start: output, count: 32))
    reply.beginCSI()
    reply.decimal(Int64(scalar))
    reply.parameter(Int64(mods + 1))
    reply.append(UInt8(ascii: "u"))
    return reply.count
}
