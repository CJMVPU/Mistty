/// A Kitty keyboard report may include arbitrarily long IME text. Stream the
/// associated scalars in bounded chunks, and validate the full text before any
/// of its scalars are emitted.
nonisolated struct KittyKeyReport {
    let key: UInt32
    let shifted: UInt32?
    let base: UInt32?
    let final: UInt8
    let modifiers: UInt8
    let event: UInt8

    private var special: Bool { final != UInt8(ascii: "u") && final != UInt8(ascii: "~") }

    func header(_ reply: inout TerminalReportWriter) -> Bool {
        reply.beginCSI()
        if special {
            if event == 0 && modifiers == 0 { return false }
            reply.decimal(1)
        } else {
            reply.decimal(Int64(key))
            if let shifted {
                reply.append(UInt8(ascii: ":"))
                reply.decimal(Int64(shifted))
            }
            if let base {
                if shifted == nil { reply.append(UInt8(ascii: ":")) }
                reply.append(UInt8(ascii: ":"))
                reply.decimal(Int64(base))
            }
        }
        let explicitEvent = special ? event != 0 : event > 1
        if explicitEvent || modifiers != 0 {
            reply.parameter(Int64(modifiers) + 1)
            if explicitEvent {
                reply.append(UInt8(ascii: ":"))
                reply.decimal(Int64(event))
            }
            return true
        }
        return false
    }

    func encode(
        text: UnsafeBufferPointer<UInt8>,
        emit: (UnsafePointer<UInt8>, Int) -> Bool
    ) -> Bool {
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 128) { buffer in
            var reply = TerminalReportWriter(bytes: buffer)
            let hasModifiers = header(&reply)
            if !special && !text.isEmpty, let valid = try? UTF8Span(validating: text.span) {
                var scalars = valid.makeUnicodeScalarIterator()
                var first = true
                while let scalar = scalars.next() {
                    let code = scalar.value
                    if code < 32 || code == 127 { continue }
                    // Two delimiters, seven decimal digits and the final byte.
                    if buffer.count - reply.count < 10 {
                        guard emit(buffer.baseAddress!, reply.count) else { return false }
                        reply.count = 0
                    }
                    if first && !hasModifiers { reply.append(UInt8(ascii: ";")) }
                    reply.append(first ? UInt8(ascii: ";") : UInt8(ascii: ":"))
                    reply.decimal(Int64(code))
                    first = false
                }
            }
            reply.append(final)
            return emit(buffer.baseAddress!, reply.count)
        }
    }
}

// Kitty functional keys have protocol-defined codes independent of keyboard layout.
nonisolated struct KittyFunctionalKey {
    let code: UInt32
    var final = UInt8(ascii: "u")
    var modifier = false

    static let entries: [PhysicalKey: Self] = [
        .escape: .init(code: 27),
        .enter: .init(code: 13),
        .tab: .init(code: 9),
        .backspace: .init(code: 127),
        .insert: .init(code: 2, final: UInt8(ascii: "~")),
        .delete: .init(code: 3, final: UInt8(ascii: "~")),
        .arrowLeft: .init(code: 1, final: UInt8(ascii: "D")),
        .arrowRight: .init(code: 1, final: UInt8(ascii: "C")),
        .arrowUp: .init(code: 1, final: UInt8(ascii: "A")),
        .arrowDown: .init(code: 1, final: UInt8(ascii: "B")),
        .pageUp: .init(code: 5, final: UInt8(ascii: "~")),
        .pageDown: .init(code: 6, final: UInt8(ascii: "~")),
        .home: .init(code: 1, final: UInt8(ascii: "H")),
        .end: .init(code: 1, final: UInt8(ascii: "F")),
        .capsLock: .init(code: 57358, modifier: true),
        .scrollLock: .init(code: 57359),
        .numLock: .init(code: 57360, modifier: true),
        .printScreen: .init(code: 57361),
        .pause: .init(code: 57362),
        .f1: .init(code: 1, final: UInt8(ascii: "P")),
        .f2: .init(code: 1, final: UInt8(ascii: "Q")),
        .f3: .init(code: 13, final: UInt8(ascii: "~")),
        .f4: .init(code: 1, final: UInt8(ascii: "S")),
        .f5: .init(code: 15, final: UInt8(ascii: "~")),
        .f6: .init(code: 17, final: UInt8(ascii: "~")),
        .f7: .init(code: 18, final: UInt8(ascii: "~")),
        .f8: .init(code: 19, final: UInt8(ascii: "~")),
        .f9: .init(code: 20, final: UInt8(ascii: "~")),
        .f10: .init(code: 21, final: UInt8(ascii: "~")),
        .f11: .init(code: 23, final: UInt8(ascii: "~")),
        .f12: .init(code: 24, final: UInt8(ascii: "~")),
        .f13: .init(code: 57376),
        .f14: .init(code: 57377),
        .f15: .init(code: 57378),
        .f16: .init(code: 57379),
        .f17: .init(code: 57380),
        .f18: .init(code: 57381),
        .f19: .init(code: 57382),
        .f20: .init(code: 57383),
        .f21: .init(code: 57384),
        .f22: .init(code: 57385),
        .f23: .init(code: 57386),
        .f24: .init(code: 57387),
        .f25: .init(code: 57388),
        .numpad0: .init(code: 57399),
        .numpad1: .init(code: 57400),
        .numpad2: .init(code: 57401),
        .numpad3: .init(code: 57402),
        .numpad4: .init(code: 57403),
        .numpad5: .init(code: 57404),
        .numpad6: .init(code: 57405),
        .numpad7: .init(code: 57406),
        .numpad8: .init(code: 57407),
        .numpad9: .init(code: 57408),
        .numpadDecimal: .init(code: 57409),
        .numpadDivide: .init(code: 57410),
        .numpadMultiply: .init(code: 57411),
        .numpadSubtract: .init(code: 57412),
        .numpadAdd: .init(code: 57413),
        .numpadEnter: .init(code: 57414),
        .numpadEqual: .init(code: 57415),
        .numpadSeparator: .init(code: 57416),
        .numpadLeft: .init(code: 57417),
        .numpadRight: .init(code: 57418),
        .numpadUp: .init(code: 57419),
        .numpadDown: .init(code: 57420),
        .numpadPageUp: .init(code: 57421),
        .numpadPageDown: .init(code: 57422),
        .numpadHome: .init(code: 57423),
        .numpadEnd: .init(code: 57424),
        .numpadInsert: .init(code: 57425),
        .numpadDelete: .init(code: 57426),
        .numpadBegin: .init(code: 57427),
        .shiftLeft: .init(code: 57441, modifier: true),
        .shiftRight: .init(code: 57447, modifier: true),
        .controlLeft: .init(code: 57442, modifier: true),
        .controlRight: .init(code: 57448, modifier: true),
        .metaLeft: .init(code: 57444, modifier: true),
        .metaRight: .init(code: 57450, modifier: true),
        .altLeft: .init(code: 57443, modifier: true),
        .altRight: .init(code: 57449, modifier: true),
    ]
}
