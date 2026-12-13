nonisolated enum SettingsDecodeError: Int32, Error {
    case syntax = 1, unknownField, duplicateField, missingField, unexpectedToken, version
    case unexpectedEnd, invalidCharacter, overflow, invalidNumber, valueTooLong

    var name: String {
        switch self {
        case .syntax: "SyntaxError"
        case .unknownField: "UnknownField"
        case .duplicateField: "DuplicateField"
        case .missingField: "MissingField"
        case .unexpectedToken: "UnexpectedToken"
        case .version: "UnsupportedSettingsVersion"
        case .unexpectedEnd: "UnexpectedEndOfInput"
        case .invalidCharacter: "InvalidCharacter"
        case .overflow: "Overflow"
        case .invalidNumber: "InvalidNumber"
        case .valueTooLong: "ValueTooLong"
        }
    }
}

/// Tokenizes a complete settings file without converting byte-valued strings or merging object keys.
nonisolated final class SettingsJSON {
    enum Token: Equatable { case object, objectEnd, array, arrayEnd, string, number, null, boolean, end }
    private enum State { case root, done, keyOrEnd, key, colon, fieldValue, objectTail, elementOrEnd, element, arrayTail }
    private let input: UnsafeBufferPointer<UInt8>
    private var index = 0
    private var stack: [State] = [.root]
    private var pending: Token?
    private(set) var value: [UInt8] = []

    init(_ input: UnsafeBufferPointer<UInt8>) { self.input = input }

    func peek() throws(SettingsDecodeError) -> Token {
        if let pending { return pending }
        let token = try advance()
        pending = token
        return token
    }

    func consume(_ expected: Token) throws(SettingsDecodeError) {
        guard try peek() == expected else { throw .unexpectedToken }
        switch expected {
        case .string: value = try string()
        case .number: try number()
        case .null: try literal("null")
        case .boolean: try literal(input[index] == 116 ? "true" : "false")
        default: break
        }
        pending = nil
    }

    func bytes(key: Bool = false) throws(SettingsDecodeError) -> [UInt8] {
        if !key, try peek() == .array {
            try consume(.array)
            var result: [UInt8] = []
            while try peek() != .arrayEnd { result.append(UInt8(try integer(maximum: 255))) }
            try consume(.arrayEnd)
            return result
        }
        try consume(.string)
        return value
    }

    func integer(maximum: UInt32 = UInt32.max) throws(SettingsDecodeError) -> UInt32 {
        let token = try peek()
        guard token == .number || token == .string else { throw .unexpectedToken }
        try consume(token)
        // Strings in older settings may use signed integers or embedded underscores.
        let negative = value.first == 45
        let body = value.dropFirst(negative || value.first == 43 ? 1 : 0)
        guard !body.isEmpty, body.first != 95, body.last != 95 else { throw .invalidCharacter }
        if !body.contains(where: { $0 == 46 || $0 == 69 || $0 == 101 }) {
            var number: UInt64 = 0
            for byte in body where byte != 95 {
                guard Self.digit(byte) else { throw .invalidCharacter }
                number = number * 10 + UInt64(byte - 48)
                if number > maximum || negative && number != 0 { throw .overflow }
            }
            return UInt32(number)
        }
        return try SettingsInteger.floating(value, maximum: maximum)
    }

    func skip() throws(SettingsDecodeError) {
        var depth = 0
        repeat {
            let token = try peek()
            switch token {
            case .end: throw .unexpectedEnd
            case .object, .array: depth += 1
            case .objectEnd, .arrayEnd: depth -= 1
            default: break
            }
            try consume(token)
        } while depth > 0
    }

    private func advance() throws(SettingsDecodeError) -> Token {
        while true {
            while index < input.count && [9, 10, 13, 32].contains(input[index]) { index += 1 }
            guard index < input.count else {
                guard stack.last == .done else { throw .unexpectedEnd }
                return .end
            }
            let byte = input[index]
            switch stack.last! {
            case .done: throw .syntax
            case .root: stack[0] = .done
            case .keyOrEnd where byte == 125, .objectTail where byte == 125:
                stack.removeLast(); index += 1; return .objectEnd
            case .elementOrEnd where byte == 93, .arrayTail where byte == 93:
                stack.removeLast(); index += 1; return .arrayEnd
            case .key, .keyOrEnd:
                guard byte == 34 else { throw .syntax }
                stack[stack.count - 1] = .colon
                return .string
            case .colon, .objectTail, .arrayTail:
                let state = stack.last!
                guard byte == (state == .colon ? 58 : 44) else { throw .syntax }
                stack[stack.count - 1] = state == .colon ? .fieldValue : state == .objectTail ? .key : .element
                index += 1
                continue
            case .fieldValue: stack[stack.count - 1] = .objectTail
            case .element, .elementOrEnd: stack[stack.count - 1] = .arrayTail
            }
            switch byte {
            case 123: stack.append(.keyOrEnd); index += 1; return .object
            case 91: stack.append(.elementOrEnd); index += 1; return .array
            case 34: return .string
            case 110: return .null
            case 116, 102: return .boolean
            case 45, 48...57: return .number
            default: throw .syntax
            }
        }
    }

    private func literal(_ text: StaticString) throws(SettingsDecodeError) {
        for byte in UnsafeBufferPointer(start: text.utf8Start, count: text.utf8CodeUnitCount) {
            guard index < input.count else { throw .unexpectedEnd }
            guard input[index] == byte else { throw .syntax }
            index += 1
        }
    }

    private static func digit(_ byte: UInt8) -> Bool { (48...57).contains(byte) }

    private func number() throws(SettingsDecodeError) {
        let start = index
        if input[index] == 45 { index += 1 }
        let digits = index
        try decimalDigits()
        if input[digits] == 48 && index > digits + 1 { throw .syntax }
        if index < input.count && input[index] == 46 { index += 1; try decimalDigits() }
        if index < input.count && (input[index] == 101 || input[index] == 69) {
            index += 1
            if index < input.count && (input[index] == 43 || input[index] == 45) { index += 1 }
            try decimalDigits()
        }
        value = Array(input[start..<index])
    }

    private func decimalDigits() throws(SettingsDecodeError) {
        guard index < input.count else { throw .unexpectedEnd }
        guard Self.digit(input[index]) else { throw .syntax }
        repeat { index += 1 } while index < input.count && Self.digit(input[index])
    }

    private func string() throws(SettingsDecodeError) -> [UInt8] {
        index += 1
        var start = index
        var result: [UInt8] = []
        while index < input.count {
            let byte = input[index]
            index += 1
            switch byte {
            case 34:
                result.append(contentsOf: input[start..<(index - 1)])
                return result
            case 92:
                result.append(contentsOf: input[start..<(index - 1)])
                try escape(into: &result)
                start = index
            case 0..<32: throw .syntax
            case 128...255: try validateUTF8(after: byte)
            default: break
            }
        }
        throw .unexpectedEnd
    }

    private func nextByte() throws(SettingsDecodeError) -> UInt8 {
        guard index < input.count else { throw .unexpectedEnd }
        defer { index += 1 }
        return input[index]
    }

    private func validateUTF8(after first: UInt8) throws(SettingsDecodeError) {
        let width: Int
        switch first {
        case 0xC2...0xDF: width = 2
        case 0xE0...0xEF: width = 3
        case 0xF0...0xF4: width = 4
        default: throw .syntax
        }
        let second = try nextByte()
        let lower: UInt8 = first == 0xE0 ? 0xA0 : first == 0xF0 ? 0x90 : 0x80
        let upper: UInt8 = first == 0xED ? 0x9F : first == 0xF4 ? 0x8F : 0xBF
        guard (lower...upper).contains(second) else { throw .syntax }
        for _ in 2..<width where !(0x80...0xBF).contains(try nextByte()) { throw .syntax }
    }

    private func escape(into result: inout [UInt8]) throws(SettingsDecodeError) {
        switch try nextByte() {
        case let byte where byte == 34 || byte == 47 || byte == 92: result.append(byte)
        case 98: result.append(8)
        case 102: result.append(12)
        case 110: result.append(10)
        case 114: result.append(13)
        case 116: result.append(9)
        case 117:
            var value = try hexQuad()
            if (0xD800...0xDBFF).contains(value) {
                guard try nextByte() == 92, try nextByte() == 117 else { throw .syntax }
                let low = try hexQuad()
                guard (0xDC00...0xDFFF).contains(low) else { throw .syntax }
                value = 0x10000 + ((value - 0xD800) << 10) + (low - 0xDC00)
            }
            guard let scalar = Unicode.Scalar(value) else { throw .syntax }
            result.append(contentsOf: scalar.utf8)
        default: throw .syntax
        }
    }

    private func hexQuad() throws(SettingsDecodeError) -> UInt32 {
        var value: UInt32 = 0
        for _ in 0..<4 {
            let byte = try nextByte()
            let digit: UInt8
            switch byte {
            case 48...57: digit = byte - 48
            case 65...70: digit = byte - 55
            case 97...102: digit = byte - 87
            default: throw .syntax
            }
            value = value << 4 | UInt32(digit)
        }
        return value
    }
}
