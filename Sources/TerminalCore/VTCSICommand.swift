// A completed CSI header produces one command. Commands that operate on a
// list of modes borrow the original parameters until the handler returns.
nonisolated struct VTCSICommand {
    enum Operation: UInt8, CaseIterable {
        case invalid, cursorUp, cursorDown, cursorRight, cursorLeft, nextLine, previousLine
        case cursorCol, cursorRow, cursorColRelative, cursorRowRelative, cursorPos
        case horizontalTab, horizontalTabBack, insertLines, deleteLines, insertBlanks
        case deleteChars, eraseChars, scrollUp, scrollDown, printRepeat
        case eraseDisplayBelow, eraseDisplayAbove, eraseDisplayComplete, eraseDisplayScrollback
        case eraseDisplayScrollComplete, eraseLineRight, eraseLineLeft, eraseLineComplete
        case tabSet, tabClearCurrent, tabClearAll, tabReset
        case setMode, resetMode, saveMode, restoreMode, requestMode
        case topAndBottomMargin, leftAndRightMargin, leftAndRightMarginAmbiguous
        case graphicRendition, modifyKeyFormat, deviceAttributes, deviceStatus, cursorStyle
        case protectedModeOff, protectedModeDec, xtversion, mouseShiftCapture
        case sizeReport, titlePush, titlePop, restoreCursor, activeStatusDisplay
        case kittyKeyboardQuery, kittyKeyboardPush, kittyKeyboardPop
        case kittyKeyboardSet, kittyKeyboardSetOr, kittyKeyboardSetNot
    }

    enum Prefix: Equatable {
        case plain, question, greater, less, equal, dollar, questionDollar, space, quote, unsupported

        init(_ bytes: UnsafeBufferPointer<UInt8>) {
            switch bytes.count {
            case 0: self = .plain
            case 1:
                switch bytes[0] {
                case UInt8(ascii: "?"): self = .question
                case UInt8(ascii: ">"): self = .greater
                case UInt8(ascii: "<"): self = .less
                case UInt8(ascii: "="): self = .equal
                case UInt8(ascii: "$"): self = .dollar
                case UInt8(ascii: " "): self = .space
                case UInt8(ascii: "\""): self = .quote
                default: self = .unsupported
                }
            case 2 where bytes[0] == UInt8(ascii: "?") && bytes[1] == UInt8(ascii: "$"):
                self = .questionDollar
            default: self = .unsupported
            }
        }
    }

    let operation: Operation
    let first: UInt16
    let second: UInt16

    init(_ operation: Operation, _ first: UInt16 = 0, _ second: UInt16 = 0) {
        self.operation = operation
        self.first = first
        self.second = second
    }

    static func decode(final: UInt8, prefix: Prefix, parameters: UnsafeBufferPointer<UInt16>) -> Self {
        let count = parameters.count
        let first = parameters.first ?? 0
        let second = count > 1 ? parameters[1] : 0
        func counted(_ operation: Operation) -> Self {
            guard prefix == .plain, count <= 1 else { return Self(.invalid) }
            return Self(operation, count == 0 ? 1 : first)
        }

        switch final {
        case UInt8(ascii: "A"), UInt8(ascii: "k"): return counted(.cursorUp)
        case UInt8(ascii: "B"): return counted(.cursorDown)
        case UInt8(ascii: "C"): return counted(.cursorRight)
        case UInt8(ascii: "D"), UInt8(ascii: "j"): return counted(.cursorLeft)
        case UInt8(ascii: "E"): return counted(.nextLine)
        case UInt8(ascii: "F"): return counted(.previousLine)
        case UInt8(ascii: "G"), UInt8(ascii: "`"): return counted(.cursorCol)
        case UInt8(ascii: "d"): return counted(.cursorRow)
        case UInt8(ascii: "a"): return counted(.cursorColRelative)
        case UInt8(ascii: "e"): return counted(.cursorRowRelative)
        case UInt8(ascii: "H"), UInt8(ascii: "f"):
            if prefix == .plain, count <= 2 { return Self(.cursorPos, count == 0 ? 1 : first, count < 2 ? 1 : second) }
        case UInt8(ascii: "I"): return counted(.horizontalTab)
        case UInt8(ascii: "Z"): return counted(.horizontalTabBack)
        case UInt8(ascii: "L"): return counted(.insertLines)
        case UInt8(ascii: "M"): return counted(.deleteLines)
        case UInt8(ascii: "P"): return counted(.deleteChars)
        case UInt8(ascii: "S"): return counted(.scrollUp)
        case UInt8(ascii: "T"): return counted(.scrollDown)
        case UInt8(ascii: "X"): return counted(.eraseChars)
        case UInt8(ascii: "b"): return counted(.printRepeat)
        case UInt8(ascii: "@"):
            if prefix == .plain, count <= 1 { return Self(.insertBlanks, max(1, first)) }
        case UInt8(ascii: "J"), UInt8(ascii: "K"):
            guard count <= 1, prefix == .plain || prefix == .question else { break }
            let selective: UInt16 = prefix == .question ? 1 : 0
            if final == UInt8(ascii: "J") {
                switch first {
                case 0: return Self(.eraseDisplayBelow, selective)
                case 1: return Self(.eraseDisplayAbove, selective)
                case 2: return Self(.eraseDisplayComplete, selective)
                case 3: return Self(.eraseDisplayScrollback, selective)
                case 22: return Self(.eraseDisplayScrollComplete, selective)
                default: break
                }
            } else {
                switch first {
                case 0: return Self(.eraseLineRight, selective)
                case 1: return Self(.eraseLineLeft, selective)
                case 2: return Self(.eraseLineComplete, selective)
                default: break
                }
            }
        case UInt8(ascii: "W"):
            guard count <= 1 else { break }
            switch (prefix, first) {
            case (.plain, 0): return Self(.tabSet)
            case (.plain, 2): return Self(.tabClearCurrent)
            case (.plain, 5): return Self(.tabClearAll)
            case (.question, 5): return Self(.tabReset)
            default: break
            }
        case UInt8(ascii: "g"):
            if prefix == .plain, count == 1 {
                if first == 0 { return Self(.tabClearCurrent) }
                if first == 3 { return Self(.tabClearAll) }
            }
        case UInt8(ascii: "h"), UInt8(ascii: "l"):
            if prefix == .plain || prefix == .question {
                return Self(final == UInt8(ascii: "h") ? .setMode : .resetMode, prefix == .plain ? 1 : 0)
            }
        case UInt8(ascii: "r"):
            if prefix == .question { return Self(.restoreMode) }
            if prefix == .plain, count <= 2 { return Self(.topAndBottomMargin, first, second) }
        case UInt8(ascii: "s"):
            if prefix == .question { return Self(.saveMode) }
            if prefix == .greater, count <= 1, first <= 1 { return Self(.mouseShiftCapture, first) }
            if prefix == .plain, count == 0 { return Self(.leftAndRightMarginAmbiguous) }
            if prefix == .plain, count <= 2 { return Self(.leftAndRightMargin, first, second) }
        case UInt8(ascii: "p"):
            if count == 1, prefix == .dollar || prefix == .questionDollar {
                return Self(.requestMode, first, prefix == .dollar ? 1 : 0)
            }
        case UInt8(ascii: "m"):
            if prefix == .plain { return Self(.graphicRendition) }
            if prefix == .greater, count <= 2 {
                switch first {
                case 0...2: return Self(.modifyKeyFormat, first)
                case 4: return Self(.modifyKeyFormat, second == 2 ? 5 : 3)
                default: break
                }
            }
        case UInt8(ascii: "n"):
            if prefix == .greater { return Self(.modifyKeyFormat, 4) }
            if count == 1, prefix == .plain || prefix == .question {
                return Self(.deviceStatus, first, prefix == .question ? 1 : 0)
            }
        case UInt8(ascii: "c"):
            switch prefix {
            case .plain: return Self(.deviceAttributes, 0)
            case .greater: return Self(.deviceAttributes, 1)
            case .equal: return Self(.deviceAttributes, 2)
            default: break
            }
        case UInt8(ascii: "q"):
            if prefix == .greater { return Self(.xtversion) }
            if prefix == .space, count <= 1, first <= 6 { return Self(.cursorStyle, first) }
            if prefix == .quote, count <= 1, first <= 2 { return Self(first == 1 ? .protectedModeDec : .protectedModeOff) }
        case UInt8(ascii: "t"):
            guard prefix == .plain else { break }
            switch (first, count) {
            case (14, 1): return Self(.sizeReport, 0)
            case (16, 1): return Self(.sizeReport, 1)
            case (18, 1): return Self(.sizeReport, 2)
            case (21, 1): return Self(.sizeReport, 3)
            case (22...23, 2...3) where second == 0 || second == 2:
                return Self(first == 22 ? .titlePush : .titlePop, count == 3 ? parameters[2] : 0)
            default: break
            }
        case UInt8(ascii: "u"): return keyboard(prefix: prefix, parameters: parameters)
        case UInt8(ascii: "}"):
            if count == 1, prefix == .dollar, first <= 1 { return Self(.activeStatusDisplay, first) }
        default: break
        }
        return Self(.invalid)
    }

    private static func keyboard(prefix: Prefix, parameters: UnsafeBufferPointer<UInt16>) -> Self {
        let first = parameters.first ?? 0
        switch prefix {
        case .plain: return Self(.restoreCursor)
        case .question: return Self(.kittyKeyboardQuery)
        case .less: return Self(.kittyKeyboardPop, parameters.count == 1 ? first : 1)
        case .greater:
            let flags = parameters.count == 1 ? first : 0
            return flags <= 31 ? Self(.kittyKeyboardPush, flags) : Self(.invalid)
        case .equal where first <= 31:
            switch parameters.count >= 2 ? parameters[1] : 1 {
            case 1: return Self(.kittyKeyboardSet, first)
            case 2: return Self(.kittyKeyboardSetOr, first)
            case 3: return Self(.kittyKeyboardSetNot, first)
            default: return Self(.invalid)
            }
        default: return Self(.invalid)
        }
    }

    var encoded: UInt64 {
        UInt64(operation.rawValue) | UInt64(first) << 16 | UInt64(second) << 32
    }
}

// Commands that change the active cursor and its tracked screen position.
nonisolated enum TerminalCursorCommand: UInt8, CaseIterable {
    case cursorUp, cursorDown, cursorLeft, cursorRight, cursorPos, cursorCol, cursorRow
    case cursorColRelative, cursorRowRelative, nextLine, previousLine, carriageReturn
    case topAndBottomMargin, leftAndRightMargin
}

// The same normalized edit is used for a direct terminal call and for a CSI
// surrounded by other edits or text in a PTY read.
nonisolated struct VTEdit {
    enum Kind: UInt8, CaseIterable { case move, line, tabMove, tabSet, tabReset, protection }
    let kind: Kind
    let operation: UInt8
    var first: UInt = 0
    var second: UInt = 0
}

nonisolated extension VTCSICommand {
    var edit: VTEdit? {
        func move(_ command: TerminalCursorCommand) -> VTEdit {
            .init(kind: .move, operation: command.rawValue, first: UInt(first), second: UInt(second))
        }
        switch operation {
        case .cursorUp: return move(.cursorUp)
        case .cursorDown: return move(.cursorDown)
        case .cursorLeft: return move(.cursorLeft)
        case .cursorRight: return move(.cursorRight)
        case .cursorPos: return move(.cursorPos)
        case .cursorCol: return move(.cursorCol)
        case .cursorRow: return move(.cursorRow)
        case .cursorColRelative: return move(.cursorColRelative)
        case .cursorRowRelative: return move(.cursorRowRelative)
        case .nextLine: return move(.nextLine)
        case .previousLine: return move(.previousLine)
        case .horizontalTab, .horizontalTabBack: return .init(kind: .tabMove, operation: operation == .horizontalTab ? 1 : 0, first: UInt(first))
        case .tabSet, .tabClearCurrent: return .init(kind: .tabSet, operation: operation == .tabSet ? 1 : 0)
        case .tabReset, .tabClearAll: return .init(kind: .tabReset, operation: operation == .tabReset ? 1 : 0)
        case .protectedModeOff, .protectedModeDec: return .init(kind: .protection, operation: operation == .protectedModeDec ? 2 : 0)
        case .insertBlanks: return .init(kind: .line, operation: UInt8(ascii: "@"), first: UInt(first))
        case .deleteChars: return .init(kind: .line, operation: UInt8(ascii: "P"), first: UInt(first))
        case .eraseChars: return .init(kind: .line, operation: UInt8(ascii: "X"), first: UInt(first))
        case .eraseLineRight: return .init(kind: .line, operation: 0, second: UInt(first))
        case .eraseLineLeft: return .init(kind: .line, operation: 1, second: UInt(first))
        case .eraseLineComplete: return .init(kind: .line, operation: 2, second: UInt(first))
        default: return nil
        }
    }
}
