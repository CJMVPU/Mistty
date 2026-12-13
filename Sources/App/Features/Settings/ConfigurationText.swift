import Darwin

/// Converts legacy configuration and theme text into arguments for the option schema.
/// Work on bytes so paths, escape sequences and unrecognized option values survive unchanged.
nonisolated enum ConfigurationText {
    static let maximumLineBytes = 4094
    enum Result: Int32 { case complete, assignmentFailed, tooLong, readFailed }
    typealias Visit = (UnsafeBufferPointer<UInt8>, Int, Int?) -> Bool

    private static func normalize(_ bytes: UnsafeMutablePointer<UInt8>, length: Int, limit: Int, stripBOM: Bool) -> (size: Int, separator: Int?) {
        var first = 0
        var last = length
        if stripBOM && last >= 3 && bytes[0] == 0xef && bytes[1] == 0xbb && bytes[2] == 0xbf { first = 3 }
        guard last - first <= limit else { return (-1, nil) }
        while first < last && outerSpace(bytes[first]) { first += 1 }
        while first < last && outerSpace(bytes[last - 1]) { last -= 1 }
        guard first < last && bytes[first] != 0x23 else { return (0, nil) }
        guard let match = memchr(bytes + first, 0x3d, last - first) else {
            memmove(bytes, bytes + first, last - first)
            return (last - first, nil)
        }
        let equal = bytes.distance(to: match.assumingMemoryBound(to: UInt8.self))
        var keyEnd = equal
        while keyEnd > first && space(bytes[keyEnd - 1]) { keyEnd -= 1 }
        let source = UnsafeBufferPointer(start: bytes, count: length)
        let value = valueRange(source, in: (equal + 1)..<last)
        let keyLength = keyEnd - first
        memmove(bytes, bytes + first, keyLength)
        bytes[keyLength] = 0x3d
        memmove(bytes + keyLength + 1, bytes + value.lowerBound, value.count)
        return (keyLength + 1 + value.count, keyLength + 2)
    }

    /// Unsigned configuration integers allow a sign, interior underscores (even
    /// repeated), and negative zero. Base prefixes are opt-in for individual fields.
    static func unsignedInteger<Bytes: BidirectionalCollection>(_ input: Bytes, allowPrefix: Bool = false) -> UInt32? where Bytes.Element == UInt8 {
        var digits = input[...]
        let negative = digits.first == 45
        if negative || digits.first == 43 { digits = digits.dropFirst() }
        var base: UInt32 = 10
        if allowPrefix, digits.count > 2, digits.first == 48 {
            switch digits.dropFirst().first {
            case 98, 66: base = 2
            case 111, 79: base = 8
            case 120, 88: base = 16
            default: break
            }
            if base != 10 { digits = digits.dropFirst(2) }
        }
        guard !digits.isEmpty, digits.first != 95, digits.last != 95 else { return nil }
        var result: UInt32 = 0
        for byte in digits {
            let digit: UInt32
            switch byte {
            case 48...57: digit = UInt32(byte - 48)
            case 65...70: digit = UInt32(byte - 65) + 10
            case 97...102: digit = UInt32(byte - 97) + 10
            case 95: continue
            default: return nil
            }
            guard digit < base, result <= (UInt32.max - digit) / base else { return nil }
            result = result * base + digit
        }
        return negative && result != 0 ? nil : result
    }

    static func copy(_ text: String, to dest: UnsafeMutablePointer<UInt8>, capacity: Int) -> Int {
        var text = text
        return text.withUTF8 {
            guard $0.count <= capacity else { return -1 }
            if let start = $0.baseAddress { dest.update(from: start, count: $0.count) }
            return $0.count
        }
    }

    static func assignmentValue(_ text: String) -> String {
        var text = text
        return text.withUTF8 { bytes in
            // Removing ASCII quotes and spacing preserves the source string's UTF-8 boundaries.
            String(validating: bytes[valueRange(bytes, in: bytes.indices)], as: UTF8.self)!
        }
    }

    private static func valueRange(_ bytes: UnsafeBufferPointer<UInt8>, in range: Range<Int>) -> Range<Int> {
        var first = range.lowerBound
        var last = range.upperBound
        while first < last && space(bytes[first]) { first += 1 }
        while first < last && space(bytes[last - 1]) { last -= 1 }
        if last - first >= 2 && bytes[first] == 0x22 && bytes[last - 1] == 0x22 {
            first += 1
            last -= 1
        }
        return first..<last
    }

    private static func space(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x09 }
    private static func outerSpace(_ byte: UInt8) -> Bool { space(byte) || byte == 0x0d }
}

nonisolated extension ConfigurationText {
    /// Bounded line storage shared by memory input and streaming theme reads.
    nonisolated struct Scanner {
        let scratch: UnsafeMutableBufferPointer<UInt8>
        let stripBOM: Bool
        private(set) var line = 0
        private var used = 0

        init(scratch: UnsafeMutableBufferPointer<UInt8>, stripBOM: Bool) {
            self.scratch = scratch
            self.stripBOM = stripBOM
            scratch[0] = 45
            scratch[1] = 45
        }

        mutating func feed(_ chunk: UnsafeBufferPointer<UInt8>, eof: Bool, visit: Visit) -> Result {
            let raw = scratch.baseAddress! + 2
            var offset = 0
            while offset < chunk.count || (eof && used > 0) {
                let start = chunk.baseAddress.map { $0 + offset }
                let newline = start.flatMap { memchr($0, 10, chunk.count - offset) }
                let count = newline.map { UnsafeRawPointer(start!).distance(to: $0) } ?? (chunk.count - offset)
                let first = stripBOM && line == 0
                guard count <= maximumLineBytes + (first ? 3 : 0) - used else { return .tooLong }
                if count > 0 { raw.advanced(by: used).update(from: start!, count: count) }
                used += count
                offset += count
                if newline != nil { offset += 1 } else if !eof { break }
                line += 1
                let (size, equal) = normalize(raw, length: used, limit: maximumLineBytes, stripBOM: first)
                used = 0
                guard size >= 0 else { return .tooLong }
                if size > 0 {
                    let bytes = UnsafeBufferPointer(start: scratch.baseAddress!, count: size + 2)
                    guard visit(bytes, line, equal) else { return .assignmentFailed }
                }
            }
            return .complete
        }
    }

    static func parse(bytes: UnsafeBufferPointer<UInt8>, fd: Int32, visit: Visit) -> Result {
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: maximumLineBytes + 5) { storage in
            var scanner = Scanner(scratch: storage, stripBOM: fd < 0)
            if fd < 0 { return scanner.feed(bytes, eof: true, visit: visit) }
            return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 4096) { buffer in
                while true {
                    let count = read(fd, buffer.baseAddress, buffer.count)
                    if count < 0 {
                        if errno == EINTR { continue }
                        return .readFailed
                    }
                    let result = scanner.feed(.init(start: buffer.baseAddress, count: count), eof: count == 0, visit: visit)
                    if count == 0 || result != .complete { return result }
                }
            }
        }
    }
}
