/// xterm function keys, cursor keys and the numeric/application keypad.
private nonisolated enum FunctionKeyFormat {
    case cursor(UInt8)
    case number(Int64)
    case function(Int64, UInt8, UInt8)
    case keypad(UInt8, UInt8)
    case control(UInt8)

    static let keys: [PhysicalKey: Self] = [
        .arrowUp: .cursor(UInt8(ascii: "A")),
        .arrowDown: .cursor(UInt8(ascii: "B")),
        .arrowRight: .cursor(UInt8(ascii: "C")),
        .arrowLeft: .cursor(UInt8(ascii: "D")),
        .home: .cursor(UInt8(ascii: "H")),
        .end: .cursor(UInt8(ascii: "F")),
        .insert: .number(2),
        .delete: .number(3),
        .pageUp: .number(5),
        .pageDown: .number(6),
        .help: .number(28),
        .contextMenu: .number(29),
        .f1: .function(1, UInt8(ascii: "P"), UInt8(ascii: "P")),
        .f2: .function(1, UInt8(ascii: "Q"), UInt8(ascii: "Q")),
        .f3: .function(13, UInt8(ascii: "~"), UInt8(ascii: "R")),
        .f4: .function(1, UInt8(ascii: "S"), UInt8(ascii: "S")),
        .f5: .number(15),
        .f6: .number(17),
        .f7: .number(18),
        .f8: .number(19),
        .f9: .number(20),
        .f10: .number(21),
        .f11: .number(23),
        .f12: .number(24),
        .f13: .number(25),
        .f14: .number(26),
        .f15: .number(28),
        .f16: .number(29),
        .f17: .number(31),
        .f18: .number(32),
        .f19: .number(33),
        .f20: .number(34),
        .f21: .number(42),
        .f22: .number(43),
        .f23: .number(44),
        .f24: .number(45),
        .f25: .number(46),
        .numpad0: .keypad(UInt8(ascii: "p"), UInt8(ascii: "0")),
        .numpad1: .keypad(UInt8(ascii: "q"), UInt8(ascii: "1")),
        .numpad2: .keypad(UInt8(ascii: "r"), UInt8(ascii: "2")),
        .numpad3: .keypad(UInt8(ascii: "s"), UInt8(ascii: "3")),
        .numpad4: .keypad(UInt8(ascii: "t"), UInt8(ascii: "4")),
        .numpad5: .keypad(UInt8(ascii: "u"), UInt8(ascii: "5")),
        .numpad6: .keypad(UInt8(ascii: "v"), UInt8(ascii: "6")),
        .numpad7: .keypad(UInt8(ascii: "w"), UInt8(ascii: "7")),
        .numpad8: .keypad(UInt8(ascii: "x"), UInt8(ascii: "8")),
        .numpad9: .keypad(UInt8(ascii: "y"), UInt8(ascii: "9")),
        .numpadDecimal: .keypad(UInt8(ascii: "n"), UInt8(ascii: ".")),
        .numpadDivide: .keypad(UInt8(ascii: "o"), UInt8(ascii: "/")),
        .numpadMultiply: .keypad(UInt8(ascii: "j"), UInt8(ascii: "*")),
        .numpadSubtract: .keypad(UInt8(ascii: "m"), UInt8(ascii: "-")),
        .numpadAdd: .keypad(UInt8(ascii: "k"), UInt8(ascii: "+")),
        .numpadEnter: .keypad(UInt8(ascii: "M"), UInt8(ascii: "\r")),
        .numpadUp: .cursor(UInt8(ascii: "A")),
        .numpadDown: .cursor(UInt8(ascii: "B")),
        .numpadRight: .cursor(UInt8(ascii: "C")),
        .numpadLeft: .cursor(UInt8(ascii: "D")),
        .numpadBegin: .cursor(UInt8(ascii: "E")),
        .numpadHome: .cursor(UInt8(ascii: "H")),
        .numpadEnd: .cursor(UInt8(ascii: "F")),
        .numpadInsert: .number(2),
        .numpadDelete: .number(3),
        .numpadPageUp: .number(5),
        .numpadPageDown: .number(6),
        .tab: .control(9),
        .enter: .control(13),
        .escape: .control(27),
        .backspace: .control(127),
    ]
}

private nonisolated extension TerminalReportWriter {
    mutating func modifyOther(_ code: UInt8, mods: UInt16) {
        beginCSI()
        decimal(27)
        parameter(Int64(mods + 1))
        parameter(Int64(code))
        append(UInt8(ascii: "~"))
    }

    mutating func functionControl(_ code: UInt8, mods: UInt16, modifyOther: Bool, backarrow: Bool) {
        if code == 127 {
            if mods == 0 || (!modifyOther && mods == 7) {
                // The original xterm-compatible table uses DECBKM for an
                // unmodified backspace and for this unbound combination.
                append(backarrow ? 8 : 127)
            } else if mods == 4 {
                append(backarrow ? 127 : 8)
            } else if modifyOther {
                self.modifyOther(code, mods: mods)
            } else {
                if mods & 2 != 0 { append(27) }
                append(mods & 4 != 0 ? 8 : 127)
            }
        } else if mods == 0 {
            append(code)
        } else if !modifyOther && mods == 2 {
            append(27)
            append(code)
        } else if !modifyOther && mods == 1 && code == 9 {
            beginCSI()
            append(UInt8(ascii: "Z"))
        } else {
            self.modifyOther(code, mods: mods)
        }
    }

    mutating func ss3(_ byte: UInt8) {
        append(27)
        append(UInt8(ascii: "O"))
        append(byte)
    }
}

/// The four mode bits are cursor application, keypad application, modifyOtherKeys
/// level 2 and DECBKM. All replies fit in the caller's 32-byte packet.
public nonisolated func encodeTerminalFunctionKey(
    _ id: UInt32, _ binding: UInt16, _ modes: UInt8, _ output: UnsafeMutablePointer<UInt8>
) -> Int {
    guard let key = PhysicalKey(protocolID: id), let format = FunctionKeyFormat.keys[key] else { return 0 }
    let mods = wireModifiers(binding)
    var reply = TerminalReportWriter(bytes: .init(start: output, count: 32))
    switch format {
    case .control(let code):
        reply.functionControl(code, mods: mods, modifyOther: modes & 4 != 0, backarrow: modes & 8 != 0)
    case .cursor(let final):
        if mods == 0 && modes & 1 != 0 {
            reply.ss3(final)
        } else {
            reply.beginCSI()
            if mods != 0 {
                reply.decimal(1)
                reply.parameter(Int64(mods + 1))
            }
            reply.append(final)
        }
    case .number(let number):
        reply.beginCSI()
        reply.decimal(number)
        if mods != 0 { reply.parameter(Int64(mods + 1)) }
        reply.append(UInt8(ascii: "~"))
    case .function(let number, let final, let plain):
        if mods == 0 {
            reply.ss3(plain)
        } else {
            reply.beginCSI()
            reply.decimal(number)
            reply.parameter(Int64(mods + 1))
            reply.append(final)
        }
    case .keypad(let final, let plain):
        if modes & 2 != 0 {
            reply.append(27)
            reply.append(UInt8(ascii: "O"))
            if mods != 0 { reply.decimal(Int64(mods + 1)) }
            reply.append(final)
        } else {
            reply.append(plain)
        }
    }
    return reply.count
}
