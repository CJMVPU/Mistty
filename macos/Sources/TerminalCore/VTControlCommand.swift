// Fixed-width controls have no numeric header. The build materializes these
// rules so the stream can execute common controls such as LF without a call
// across the native bridge for each byte.
nonisolated struct VTControlCommand {
    enum Operation: UInt8, CaseIterable {
        case invalid, ignore, enquiry, bell, backspace, horizontalTab, linefeed, carriageReturn
        case invokeCharset, configureCharset, saveCursor, restoreCursor, decaln, index
        case nextLine, tabSet, reverseIndex, protectedModeIso, protectedModeOff
        case deviceAttributes, fullReset, keypadApplication, keypadNumeric
    }

    enum Intermediate: UInt8, CaseIterable {
        case none, hash, g0, g1, g2, g3, unsupported

        init(byte: UInt8) {
            switch byte {
            case UInt8(ascii: "#"): self = .hash
            case UInt8(ascii: "("): self = .g0
            case UInt8(ascii: ")"): self = .g1
            case UInt8(ascii: "*"): self = .g2
            case UInt8(ascii: "+"): self = .g3
            default: self = .unsupported
            }
        }

        var slot: UInt8? {
            switch self {
            case .g0: 0
            case .g1: 1
            case .g2: 2
            case .g3: 3
            default: nil
            }
        }
    }

    let operation: Operation
    var slot: UInt8 = 0
    var charset: UInt8 = 0
    var rightBank = false
    var singleShift = false

    static func execute(_ byte: UInt8) -> Self {
        if byte > 0x7f { return escape(final: byte - 0x40, intermediate: .none) }
        switch byte {
        case 0...2: return Self(operation: .ignore)
        case 5: return Self(operation: .enquiry)
        case 7: return Self(operation: .bell)
        case 8: return Self(operation: .backspace)
        case 9: return Self(operation: .horizontalTab)
        case 10...12: return Self(operation: .linefeed)
        case 13: return Self(operation: .carriageReturn)
        case 14: return Self(operation: .invokeCharset, slot: 1)
        case 15: return Self(operation: .invokeCharset, slot: 0)
        default: return Self(operation: .invalid)
        }
    }

    static func escape(final: UInt8, intermediate: Intermediate) -> Self {
        if final == UInt8(ascii: "\\") { return Self(operation: .ignore) }
        if let slot = intermediate.slot {
            switch final {
            case UInt8(ascii: "B"): return Self(operation: .configureCharset, slot: slot, charset: 1)
            case UInt8(ascii: "A"): return Self(operation: .configureCharset, slot: slot, charset: 2)
            case UInt8(ascii: "0"): return Self(operation: .configureCharset, slot: slot, charset: 3)
            default: return Self(operation: .invalid)
            }
        }
        if intermediate == .hash, final == UInt8(ascii: "8") { return Self(operation: .decaln) }
        guard intermediate == .none else { return Self(operation: .invalid) }
        switch final {
        case UInt8(ascii: "7"): return Self(operation: .saveCursor)
        case UInt8(ascii: "8"): return Self(operation: .restoreCursor)
        case UInt8(ascii: "D"): return Self(operation: .index)
        case UInt8(ascii: "E"): return Self(operation: .nextLine)
        case UInt8(ascii: "H"): return Self(operation: .tabSet)
        case UInt8(ascii: "M"): return Self(operation: .reverseIndex)
        case UInt8(ascii: "N"): return Self(operation: .invokeCharset, slot: 2, singleShift: true)
        case UInt8(ascii: "O"): return Self(operation: .invokeCharset, slot: 3, singleShift: true)
        case UInt8(ascii: "V"): return Self(operation: .protectedModeIso)
        case UInt8(ascii: "W"): return Self(operation: .protectedModeOff)
        case UInt8(ascii: "Z"): return Self(operation: .deviceAttributes)
        case UInt8(ascii: "c"): return Self(operation: .fullReset)
        case UInt8(ascii: "n"): return Self(operation: .invokeCharset, slot: 2)
        case UInt8(ascii: "o"): return Self(operation: .invokeCharset, slot: 3)
        case UInt8(ascii: "~"): return Self(operation: .invokeCharset, slot: 1, rightBank: true)
        case UInt8(ascii: "}"): return Self(operation: .invokeCharset, slot: 2, rightBank: true)
        case UInt8(ascii: "|"): return Self(operation: .invokeCharset, slot: 3, rightBank: true)
        case UInt8(ascii: "="): return Self(operation: .keypadApplication)
        case UInt8(ascii: ">"): return Self(operation: .keypadNumeric)
        default: return Self(operation: .invalid)
        }
    }

    var encoded: UInt16 {
        UInt16(operation.rawValue) | UInt16(slot) << 8 | UInt16(charset) << 10
            | (rightBank ? 1 << 12 : 0) | (singleShift ? 1 << 13 : 0)
    }
}
