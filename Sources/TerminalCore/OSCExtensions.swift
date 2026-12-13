// Kitty accepts only valid UTF-8 without C0, DEL or C1 controls.
public nonisolated func isOSCSafeUTF8(_ input: UnsafePointer<UInt8>, _ count: Int) -> Bool {
    let bytes = UnsafeBufferPointer(start: input, count: count)
    var index = 0
    while index < count, bytes[index] < 128 {
        if bytes[index] < 32 || bytes[index] == 127 { return false }
        index += 1
    }
    var iterator = bytes[index..<count].makeIterator()
    var decoder = UTF8()
    while true {
        switch decoder.decode(&iterator) {
        case .scalarValue(let scalar):
            if scalar.value < 32 || (127...159).contains(scalar.value) { return false }
        case .emptyInput: return true
        case .error: return false
        }
    }
}

nonisolated extension OSCText {
    func context() -> OSCTextResult {
        let start: Int
        let action: Int
        if bytes.count >= 6 && matches(0..<6, "start=") {
            start = 6
            action = 0
        } else if bytes.count >= 4 && matches(0..<4, "end=") {
            start = 4
            action = 1
        } else {
            if !bytes.isEmpty { warn(.contextPrefix, 0..<min(10, bytes.count)) }
            return .init(.invalid)
        }
        guard start < bytes.count else {
            warn(.contextMissingId)
            return .init(.invalid)
        }
        let end = find(UInt8(ascii: ";"), from: start, until: bytes.count) ?? bytes.count
        guard (1...64).contains(end - start) else {
            warn(.contextIdLength, value: end - start)
            return .init(.invalid)
        }
        for index in start..<end where !(32...126).contains(bytes[index]) {
            warn(.contextCharacter, value: Int(bytes[index]))
            return .init(.invalid)
        }
        let metadata = min(end + 1, bytes.count)..<bytes.count
        return .init(.context, start..<end, metadata, value: action)
    }

    func kittyPayload(_ kind: OSCTextKind) -> OSCTextResult {
        let all = 0..<bytes.count
        guard let split = find(UInt8(ascii: ";"), from: 0, until: bytes.count) else { return .init(kind, all) }
        let payload = (split + 1)..<bytes.count
        return .init(kind, 0..<split, payload)
    }

    func kittyNotification() -> OSCTextResult {
        guard let split = find(UInt8(ascii: ";"), from: 0, until: bytes.count) else {
            warn(.notificationSemicolon)
            return .init(.invalid)
        }
        let payload = (split + 1)..<bytes.count
        if payload.count > 2048 {
            let limit = isKittyNotificationEncoded(bytes.baseAddress!, split) ? 4096 : 2048
            if payload.count > limit {
                warn(.notificationLength, payload, value: limit)
                return .init(.invalid)
            }
        }
        guard isOSCSafeUTF8(bytes.baseAddress! + payload.lowerBound, payload.count) else {
            warn(.notificationEncoding)
            return .init(.invalid)
        }
        return .init(.kittyNotification, 0..<split, payload)
    }

    // Text sizing accepts a four-bit unsigned integer with an optional sign
    // and internal underscores. Negative zero also represents zero.
    func smallNumber(_ range: Range<Int>) -> Int? {
        var start = range.lowerBound
        guard start < range.upperBound else { return nil }
        let negative = bytes[start] == UInt8(ascii: "-")
        if negative || bytes[start] == UInt8(ascii: "+") { start += 1 }
        guard start < range.upperBound, bytes[start] != UInt8(ascii: "_"), bytes[range.upperBound - 1] != UInt8(ascii: "_") else { return nil }
        var value = 0
        for index in start..<range.upperBound {
            let byte = bytes[index]
            if byte == UInt8(ascii: "_") { continue }
            let digit = byte &- UInt8(ascii: "0")
            guard digit < 10 else { return nil }
            value = value * 10 + Int(digit)
            if value > 15 { return nil }
        }
        return negative && value != 0 ? nil : value
    }

    func kittySizing() -> OSCTextResult {
        guard let split = find(UInt8(ascii: ";"), from: 0, until: bytes.count) else {
            warn(.sizingSemicolon)
            return invalid
        }
        let payload = (split + 1)..<bytes.count
        guard payload.count <= 4096 else {
            warn(.sizingLength)
            return invalid
        }
        guard isOSCSafeUTF8(bytes.baseAddress! + payload.lowerBound, payload.count) else {
            warn(.sizingEncoding)
            return invalid
        }
        var scale = 1, width = 0, numerator = 0, denominator = 0, vertical = 0, horizontal = 0
        var start = 0
        while split > 0 && start <= split {
            let end = find(UInt8(ascii: ":"), from: start, until: split) ?? split
            defer { start = end + 1 }
            let equal = find(UInt8(ascii: "="), from: start, until: end) ?? end
            guard equal - start == 1 else {
                warn(.sizingKeyLength)
                continue
            }
            guard equal < end else {
                warn(.sizingMissingValue)
                continue
            }
            let valueEnd = find(UInt8(ascii: "="), from: equal + 1, until: end) ?? end
            guard let value = smallNumber((equal + 1)..<valueEnd) else {
                warn(.sizingInvalidValue, value: Int(bytes[start]))
                continue
            }
            switch bytes[start] {
            case UInt8(ascii: "s") where (1...7).contains(value): scale = value
            case UInt8(ascii: "w") where value <= 7: width = value
            case UInt8(ascii: "n"): numerator = value
            case UInt8(ascii: "d"): denominator = value
            case UInt8(ascii: "v") where value < 3: vertical = value
            case UInt8(ascii: "h") where value < 3: horizontal = value
            case UInt8(ascii: "s"), UInt8(ascii: "w"), UInt8(ascii: "v"), UInt8(ascii: "h"):
                warn(.sizingInvalidValue, value: Int(bytes[start]))
            default: warn(.sizingUnknownKey, value: Int(bytes[start]))
            }
        }
        let flags = scale | width << 3 | numerator << 6 | denominator << 10 | vertical << 14 | horizontal << 16
        return .init(.kittySizing, payload, value: flags, terminated: true)
    }
}

// The first valid e= field determines whether a Kitty notification carries
// Base64. Both payload length validation and subsequent metadata reads use it.
public nonisolated func isKittyNotificationEncoded(_ raw: UnsafePointer<UInt8>, _ length: Int) -> Bool {
    let bytes = UnsafeBufferPointer(start: raw, count: length)
    func whitespace(_ byte: UInt8) -> Bool { byte == UInt8(ascii: " ") || (9...13).contains(byte) }
    func trimmed(_ range: Range<Int>) -> Range<Int> {
        var start = range.lowerBound, end = range.upperBound
        while start < end && whitespace(bytes[start]) { start += 1 }
        while start < end && whitespace(bytes[end - 1]) { end -= 1 }
        return start..<end
    }
    func permitted(_ byte: UInt8) -> Bool {
        // Printable ASCII except space, quote, apostrophe, colon, semicolon,
        // angle brackets, backslash and vertical bar.
        switch byte {
        case 33, 35...38, 40...57, 61, 63...91, 93...123, 125...126: return true
        default: return false
        }
    }
    var start = 0
    while start < length {
        var end = start
        while end < length && bytes[end] != UInt8(ascii: ":") { end += 1 }
        defer { start = end + 1 }
        var equal = start
        while equal < end && bytes[equal] != UInt8(ascii: "=") { equal += 1 }
        guard equal != end else { continue }
        let key = trimmed(start..<equal)
        guard key.count == 1, bytes[key.lowerBound] == UInt8(ascii: "e") else { continue }
        let value = trimmed((equal + 1)..<end)
        guard value.allSatisfy({ permitted(bytes[$0]) }) else { continue }
        return value.count == 1 && bytes[value.lowerBound] == UInt8(ascii: "1")
    }
    return false
}
