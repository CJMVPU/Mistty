nonisolated enum TerminalPromptAction: UInt8 {
    case freshLine, newPrompt, newCommand, promptStart, input, inputUntilEOL, output, endCommand
}

// Offsets borrow the original OSC capture. A trailing NUL, when required,
// is appended by the capture owner after decoding, so a reallocating write
// cannot invalidate a pointer retained by this decoder.
nonisolated enum OSCTextKind: UInt8, CaseIterable {
    case invalid, ignored, title, icon, directory, mouse, clipboard, hyperlink, endHyperlink
    case notification, sleep, messageBox, tabTitle, resetTabTitle, progress, waitInput
    case guiMacro, runProcess, environment, emulation, comment, prompt, dragDrop
    case kittyClipboard, kittySizing, kittyNotification, context, color, kittyColor
}

/// A raw observer sees the decoded command even when the terminal ignores its effect.
nonisolated enum OSCStreamAction: UInt8, CaseIterable {
    case ignore, unsupported, ignoredIcon, invalidTitle, unknownMouse
    case windowTitle, reportPwd, mouseShape, clipboardContents, startHyperlink, endHyperlink
    case showDesktopNotification, progressReport, semanticPrompt, kittyDnd, kittyClipboard, colorOperation, kittyColorReport
}

nonisolated struct OSCTextResult {
    let kind: OSCTextKind
    let firstStart: Int
    let firstCount: Int
    let secondStart: Int
    let secondCount: Int
    let value: Int
    let extra: Int
    let terminated: Bool

    init(_ kind: OSCTextKind, _ first: Range<Int>? = nil, _ second: Range<Int>? = nil,
         value: Int = 0, extra: Int = 0, terminated: Bool = false) {
        self.kind = kind
        firstStart = first?.lowerBound ?? -1
        firstCount = first?.count ?? 0
        secondStart = second?.lowerBound ?? -1
        secondCount = second?.count ?? 0
        self.value = value
        self.extra = extra
        self.terminated = terminated
    }
}

public typealias OSCWarningSink = @convention(c) (UInt8, UnsafePointer<UInt8>?, Int, Int) -> Void

nonisolated enum OSCColorAction: UInt8, CaseIterable { case query, set, reset, resetPalette, resetSpecial }

nonisolated enum OSCWarning: UInt8, CaseIterable {
    case hyperlinkKey, rxvtExtension, rxvtTitle
    case contextPrefix, contextMissingId, contextIdLength, contextCharacter
    case notificationSemicolon, notificationLength, notificationEncoding
    case sizingSemicolon, sizingLength, sizingEncoding, sizingKeyLength, sizingMissingValue
    case sizingUnknownKey, sizingInvalidValue, colorCount, colorEmptyKey, colorUnknownKey, missingAllocator, ignoredITermKey
    case colorInvalidSpec, ansiColorAllocation, kittyColorAllocation
}

nonisolated struct OSCText {
    let bytes: UnsafeMutableBufferPointer<UInt8>
    let warnings: OSCWarningSink

    func warn(_ warning: OSCWarning, _ range: Range<Int> = 0..<0, value: Int = 0) {
        warnings(warning.rawValue, bytes.baseAddress! + range.lowerBound, range.count, value)
    }

    func find(_ byte: UInt8, from start: Int, until end: Int) -> Int? {
        for index in start..<end where bytes[index] == byte { return index }
        return nil
    }

    func matches(_ range: Range<Int>, _ string: StaticString, foldingCase: Bool = false) -> Bool {
        guard range.count == string.utf8CodeUnitCount else { return false }
        let source = string.utf8Start
        for index in 0..<range.count {
            let ch = bytes[range.lowerBound + index]
            let lower = foldingCase && (65...90).contains(ch) ? ch + 32 : ch
            if lower != source[index] { return false }
        }
        return true
    }

    var invalid: OSCTextResult { .init(.invalid, terminated: true) }

    func clipboard() -> OSCTextResult {
        guard !bytes.isEmpty else { return invalid }
        if bytes[0] == UInt8(ascii: ";") { return .init(.clipboard, 1..<bytes.count, value: 99, terminated: true) }
        guard bytes.count >= 2, bytes[1] == UInt8(ascii: ";") else { return invalid }
        return .init(.clipboard, 2..<bytes.count, value: Int(bytes[0]), terminated: true)
    }

    func hyperlink() -> OSCTextResult {
        let end = bytes.count
        guard let split = find(UInt8(ascii: ";"), from: 0, until: end) else { return invalid }
        bytes[split] = 0
        for index in 0..<split where bytes[index] == UInt8(ascii: ":") { bytes[index] = 0 }
        var start = 0
        var id: Range<Int>?
        while start < split,
              let next = find(0, from: start + 1, until: split + 1),
              let equal = find(UInt8(ascii: "="), from: start, until: next) {
            if matches(start..<equal, "id") {
                if equal + 1 < next { id = (equal + 1)..<next }
            } else {
                warn(.hyperlinkKey, start..<equal)
            }
            start = next + 1
        }
        if split + 1 == end { return .init(id == nil ? .endHyperlink : .invalid, terminated: true) }
        return .init(.hyperlink, (split + 1)..<end, id, terminated: true)
    }

    func notification() -> OSCTextResult {
        guard let key = find(UInt8(ascii: ";"), from: 0, until: bytes.count) else { return invalid }
        guard matches(0..<key, "notify") else {
            warn(.rxvtExtension, 0..<key)
            return invalid
        }
        guard let title = find(UInt8(ascii: ";"), from: key + 1, until: bytes.count) else {
            warn(.rxvtTitle)
            return invalid
        }
        bytes[title] = 0
        return .init(.notification, (key + 1)..<title, (title + 1)..<bytes.count, terminated: true)
    }

    func iterm() -> OSCTextResult {
        let end = bytes.count
        let equal = find(UInt8(ascii: "="), from: 0, until: end) ?? end
        let ignored = OSCTextResult(.ignored, 0..<equal, terminated: true)
        guard equal < end else { return ignored }
        bytes[equal] = 0
        let start = equal + 1
        guard start < end else { return ignored }
        if matches(0..<equal, "currentdir", foldingCase: true) {
            return .init(.directory, start..<end, terminated: true)
        }
        guard matches(0..<equal, "copy", foldingCase: true), bytes[start] == UInt8(ascii: ":"), start + 1 < end,
              end != start + 2 || bytes[start + 1] != UInt8(ascii: "?") else { return ignored }
        // iTerm's Copy always uses ST, independent of the incoming terminator.
        return .init(.clipboard, (start + 1)..<end, value: 99, extra: 1, terminated: true)
    }

    func prompt() -> OSCTextResult {
        guard let first = bytes.first else { return .init(.invalid) }
        let action: TerminalPromptAction
        switch first {
        case UInt8(ascii: "L"): action = .freshLine
        case UInt8(ascii: "A"): action = .newPrompt
        case UInt8(ascii: "N"): action = .newCommand
        case UInt8(ascii: "P"): action = .promptStart
        case UInt8(ascii: "B"): action = .input
        case UInt8(ascii: "I"): action = .inputUntilEOL
        case UInt8(ascii: "C"): action = .output
        case UInt8(ascii: "D"): action = .endCommand
        default: return .init(.invalid)
        }
        if bytes.count == 1 { return .init(.prompt, value: Int(action.rawValue)) }
        guard action != .freshLine, bytes[1] == UInt8(ascii: ";") else { return .init(.invalid) }
        return .init(.prompt, 2..<bytes.count, value: Int(action.rawValue))
    }

    func unsigned(from start: Int) -> UInt? {
        guard start < bytes.count, bytes[start] != UInt8(ascii: "_"), bytes[bytes.count - 1] != UInt8(ascii: "_") else { return nil }
        var result: UInt = 0
        for index in start..<bytes.count {
            if bytes[index] == UInt8(ascii: "_") { continue }
            let digit = bytes[index] &- UInt8(ascii: "0")
            guard digit < 10, result <= (UInt.max - UInt(digit)) / 10 else { return nil }
            result = result * 10 + UInt(digit)
        }
        return result
    }

    func progress() -> OSCTextResult? {
        guard bytes.count > 2, (48...52).contains(bytes[2]) else { return nil }
        let state = Int(bytes[2] - 48)
        var percent = state == 1 ? 0 : -1
        if state != 0 && state != 3 && bytes.count > 3 && bytes[3] == UInt8(ascii: ";") {
            percent = unsigned(from: 4).map { Int(min($0, 100)) } ?? -1
        }
        return .init(.progress, value: state, extra: percent)
    }

    func conEmu() -> OSCTextResult {
        let end = bytes.count
        let fallback = OSCTextResult(.notification, nil, 0..<end, terminated: true)
        guard let first = bytes.first else { return fallback }
        if first == UInt8(ascii: "5") { return .init(.waitInput) }
        guard end >= 2 else { return fallback }
        if first == UInt8(ascii: "1") && bytes[1] == UInt8(ascii: "2") { return .init(.prompt, value: 1) }
        if first == UInt8(ascii: "1") && bytes[1] == UInt8(ascii: "0") {
            if end == 2 { return .init(.emulation, value: 1, extra: 1) }
            guard end >= 4, bytes[2] == UInt8(ascii: ";"), (48...51).contains(bytes[3]) else { return fallback }
            let mode = Int(bytes[3] - 48)
            return .init(.emulation, value: mode < 2 ? mode : -1, extra: mode & 1)
        }
        if first == UInt8(ascii: "1") && bytes[1] == UInt8(ascii: "1") && end >= 3 && bytes[2] == UInt8(ascii: ";") {
            return .init(.comment, 3..<end, terminated: true)
        }
        guard bytes[1] == UInt8(ascii: ";") else { return fallback }
        let rest = 2..<end
        switch first {
        case UInt8(ascii: "1"):
            let value = unsigned(from: 2).flatMap(UInt16.init(exactly:)) ?? 100
            return .init(.sleep, value: Int(min(value, 10_000)))
        case UInt8(ascii: "2"): return .init(.messageBox, rest, terminated: true)
        case UInt8(ascii: "3"): return rest.isEmpty ? .init(.resetTabTitle) : .init(.tabTitle, rest, terminated: true)
        case UInt8(ascii: "4"): return progress() ?? fallback
        case UInt8(ascii: "6"): return .init(.guiMacro, rest, terminated: true)
        case UInt8(ascii: "7"): return .init(.runProcess, rest, terminated: true)
        case UInt8(ascii: "8"): return .init(.environment, rest, terminated: true)
        case UInt8(ascii: "9"): return .init(.directory, rest, terminated: true)
        default: return fallback
        }
    }

    func decode(_ number: UInt16) -> OSCTextResult {
        switch number {
        case 8: return hyperlink()
        case 9: return conEmu()
        case 52: return clipboard()
        case 66: return kittySizing()
        case 72: return kittyPayload(.dragDrop)
        case 99: return kittyNotification()
        case 3008: return context()
        case 5522: return kittyPayload(.kittyClipboard)
        case 777: return notification()
        case 1337: return iterm()
        default: return .init(.invalid)
        }
    }
}
