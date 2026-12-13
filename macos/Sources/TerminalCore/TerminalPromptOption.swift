// The shell owns the bytes. Text options and numeric exit status borrow a
// range, including an explicitly empty value; enumerated options decode here.
nonisolated enum TerminalPromptOption: UInt8 {
    case aid, click, kind, error, commandLine, commandURL, redraw, specialKey, clickEvents, exitCode

    struct Value {
        let range: Range<Int>
        let tag: Int32
    }

    private var key: StaticString {
        switch self {
        case .aid: "aid"
        case .click: "cl"
        case .kind: "k"
        case .error: "err"
        case .commandLine: "cmdline"
        case .commandURL: "cmdline_url"
        case .redraw: "redraw"
        case .specialKey: "special_key"
        case .clickEvents: "click_events"
        case .exitCode: ""
        }
    }

    func read(_ bytes: UnsafeBufferPointer<UInt8>) -> Value? {
        var start = 0
        while start < bytes.count {
            let end = bytes[start...].firstIndex(of: UInt8(ascii: ";")) ?? bytes.count
            if self == .exitCode { return Value(range: start..<end, tag: 0) }
            if let separator = bytes[start..<end].firstIndex(of: UInt8(ascii: "=")),
               key.withUTF8Buffer({ bytes[start..<separator].elementsEqual($0) }) {
                let range = (separator + 1)..<end
                return tag(for: bytes[range]).map { Value(range: range, tag: $0) }
            }
            start = end + 1
        }
        return nil
    }

    private func tag(for bytes: Slice<UnsafeBufferPointer<UInt8>>) -> Int32? {
        func matches(_ literal: StaticString) -> Bool {
            literal.withUTF8Buffer { bytes.elementsEqual($0) }
        }
        switch self {
        case .click:
            if matches("line") { return 0 }
            if matches("m") { return 1 }
            if matches("v") { return 2 }
            return matches("w") ? 3 : nil
        case .kind:
            if matches("i") { return 0 }
            if matches("r") { return 1 }
            if matches("c") { return 2 }
            return matches("s") ? 3 : nil
        case .redraw:
            if matches("1") { return 0 }
            if matches("0") { return 1 }
            return matches("last") ? 2 : nil
        case .specialKey:
            if matches("0") { return 0 }
            return matches("1") ? 1 : nil
        case .clickEvents:
            if matches("1") { return 0 }
            return matches("2") ? 1 : nil
        case .aid, .error, .commandLine, .commandURL, .exitCode: return 0
        }
    }
}
