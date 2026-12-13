/// Comma-separated key:value configuration. Delimiters in double quotes stay
/// inside a field and escapes are validated even outside quoted values.
nonisolated struct ConfigurationFields {
    enum Failure: Int32, Error { case invalid = 1, unclosedQuote, unfinishedEscape, illegalEscape, rejected, valueRequired }
    typealias Bytes = UnsafeBufferPointer<UInt8>
    let bytes: Bytes
    var index = 0

    mutating func next() throws(Failure) -> Range<Int>? {
        guard index < bytes.count else { return nil }
        let start = index
        var quoted = false
        while index < bytes.count {
            let byte = bytes[index]
            index += 1
            switch byte {
            case 44 where !quoted: return start..<(index - 1)
            case 34: quoted.toggle()
            case 92: _ = try escape(limit: bytes.count)
            default: break
            }
        }
        guard !quoted else { throw .unclosedQuote }
        return start..<index
    }

    private func hex(_ byte: UInt8) throws(Failure) -> UInt32 {
        switch byte {
        case 48...57: UInt32(byte - 48)
        case 65...70: UInt32(byte - 55)
        case 97...102: UInt32(byte - 87)
        default: throw .illegalEscape
        }
    }

    /// Returns a single byte or a Unicode code point, preserving the distinction
    /// between a raw hex escape and an encoded scalar.
    mutating func escape(limit: Int) throws(Failure) -> (UInt32, unicode: Bool) {
        guard index < limit else { throw .unfinishedEscape }
        let code = bytes[index]
        index += 1
        switch code {
        case 110: return (10, false)
        case 114: return (13, false)
        case 116: return (9, false)
        case 34, 39, 92: return (UInt32(code), false)
        case 120:
            var value: UInt32 = 0
            for _ in 0..<2 {
                guard index < limit else { throw .unfinishedEscape }
                value = try value << 4 | hex(bytes[index])
                index += 1
            }
            return (value, false)
        case 117:
            guard index < limit else { throw .unfinishedEscape }
            guard bytes[index] == 123 else { throw .illegalEscape }
            index += 1
            let start = index
            var value: UInt32 = 0
            while index < limit && bytes[index] != 125 {
                value = try value << 4 | hex(bytes[index])
                index += 1
                guard value <= 0x10ffff else { throw .illegalEscape }
            }
            guard index < limit else { throw .unfinishedEscape }
            index += 1
            guard index > start + 1 else { throw .illegalEscape }
            return (value, true)
        default: throw .illegalEscape
        }
    }

    func trim(_ range: Range<Int>) -> Range<Int> {
        var first = range.lowerBound
        var last = range.upperBound
        while first < last && (bytes[first] == 32 || bytes[first] == 9) { first += 1 }
        while first < last && (bytes[last - 1] == 32 || bytes[last - 1] == 9) { last -= 1 }
        return first..<last
    }

    /// Byte escapes remain binary, including NUL. Unicode escapes expand as UTF-8.
    func literalBytes() throws(Failure) -> [UInt8] {
        var reader = self
        var result: [UInt8] = []
        while reader.index < bytes.count {
            let byte = bytes[reader.index]
            reader.index += 1
            if byte != 92 { result.append(byte); continue }
            let (code, unicode) = try reader.escape(limit: bytes.count)
            if unicode {
                guard let scalar = Unicode.Scalar(code) else { throw .invalid }
                result.append(contentsOf: String(scalar).utf8)
            } else { result.append(UInt8(code)) }
        }
        return result
    }

    private func decoded(_ range: Range<Int>) throws(Failure) -> [UInt8] {
        var reader = self
        reader.index = range.lowerBound + 1
        var value: [UInt8] = []
        while reader.index < range.upperBound {
            let byte = bytes[reader.index]
            reader.index += 1
            switch byte {
            case 34: return value
            case 10: throw .invalid
            case 92:
                let escaped = try reader.escape(limit: range.upperBound)
                if escaped.unicode {
                    guard let scalar = Unicode.Scalar(escaped.0) else { throw .invalid }
                    value.append(contentsOf: String(scalar).utf8)
                } else { value.append(UInt8(escaped.0)) }
            default: value.append(byte)
            }
        }
        throw .invalid
    }

    mutating func forEach(_ field: (Bytes, Bytes) -> Bool) throws(Failure) {
        while let entry = try next() {
            guard let colon = bytes[entry].firstIndex(of: 58) else { throw .invalid }
            let key = Bytes(rebasing: bytes[trim(entry.lowerBound..<colon)])
            let range = trim((colon + 1)..<entry.upperBound)
            let accepted: Bool
            if range.count >= 2 && bytes[range.lowerBound] == 34 && bytes[range.upperBound - 1] == 34 {
                accepted = try decoded(range).withUnsafeBufferPointer { field(key, $0) }
            } else {
                accepted = field(key, .init(rebasing: bytes[range]))
            }
            guard accepted else { throw .rejected }
        }
    }
}
