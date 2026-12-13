import Foundation
import GhosttyKit

/// Configuration rows for font fallback mappings and clipboard substitutions.
/// Font names preserve arbitrary bytes. Clipboard strings must be UTF-8.
nonisolated enum CodepointMapping {
    typealias Bytes = Slice<UnsafeBufferPointer<UInt8>>
    enum Failure: Error { case invalid }

    private static func space(_ byte: UInt8) -> Bool { byte == 32 || byte == 9 }

    private static func trim(_ text: Bytes) -> Bytes {
        var first = text.startIndex
        var last = text.endIndex
        while first < last && space(text[first]) { first += 1 }
        while first < last && space(text[last - 1]) { last -= 1 }
        return text[first..<last]
    }

    private static func digit(_ byte: UInt8) -> UInt32? {
        switch byte {
        case 48...57: UInt32(byte - 48)
        case 65...70: UInt32(byte - 55)
        case 97...102: UInt32(byte - 87)
        default: nil
        }
    }

    private static func hex(_ text: Bytes, replacement: Bool) throws -> UInt32 {
        var text = text
        let negative = replacement && text.first == 45
        if negative || (replacement && text.first == 43) { text = text.dropFirst() }
        guard !text.isEmpty, text.first != 95, text.last != 95 else { throw Failure.invalid }
        var value: UInt32 = 0
        for byte in text {
            if replacement && byte == 95 { continue }
            guard let next = digit(byte) else { throw Failure.invalid }
            value = value << 4 | next
            guard value <= 0x1fffff else { throw Failure.invalid }
        }
        guard !negative || value == 0 else { throw Failure.invalid }
        return value
    }

    private struct Ranges {
        var text: Bytes

        mutating func point() throws -> UInt32 {
            guard text.starts(with: "U+".utf8) else { throw Failure.invalid }
            text = text.dropFirst(2)
            let digits = text.prefix { digit($0) != nil }
            let result = try hex(digits, replacement: false)
            text = text.dropFirst(digits.count)
            return result
        }

        mutating func read(into pairs: inout [UInt32]) throws {
            while !text.isEmpty {
                let first = try point()
                text = text.drop(while: space)
                let isRange = text.first == 45
                let last: UInt32
                if isRange {
                    text = text.dropFirst().drop(while: space)
                    last = try point()
                    guard first <= last else { throw Failure.invalid }
                    text = text.drop(while: space)
                } else {
                    last = first
                }
                if !text.isEmpty {
                    guard text.first == 44 else { throw Failure.invalid }
                    text = text.dropFirst().drop(while: space)
                    // A trailing comma after a range is accepted by existing configuration files.
                    guard isRange || !text.isEmpty else { throw Failure.invalid }
                }
                pairs.append(first)
                pairs.append(last)
            }
        }
    }

    static func assign(_ input: UnsafeBufferPointer<UInt8>, clipboard: Bool, into slot: UnsafeMutablePointer<ghostty_config_mappings_s>) -> Int32 {
        if input.isEmpty {
            if let owner = slot.pointee.owner { releaseConfigurationMappings(owner) }
            slot.pointee = .init()
            return 0
        }
        guard let equal = input.firstIndex(of: 61) else { return 3 }
        let value = trim(input[(equal + 1)...])
        var scalar: Int32 = -1
        if clipboard {
            if value.starts(with: "U+".utf8) {
                guard let point = try? hex(value.dropFirst(2), replacement: true) else { return 3 }
                scalar = Int32(point)
            } else if String(validating: value, as: UTF8.self) == nil { return 3 }
        }
        var ranges = Ranges(text: trim(input[..<equal]))
        var pairs: [UInt32] = []
        var valid = true
        do { try ranges.read(into: &pairs) } catch { valid = false }
        // Valid earlier ranges survive a later diagnostic. Apply once per config row.
        if !pairs.isEmpty {
            let store: Store
            if let owner = slot.pointee.owner {
                store = Store.borrow(owner)
            } else {
                store = Store()
                slot.pointee.owner = Unmanaged.passRetained(store).toOpaque()
            }
            let text = Data((scalar < 0 ? Array(value) : []) + [0]) as NSData
            for index in stride(from: 0, to: pairs.count, by: 2) {
                store.rows.append(Row(first: pairs[index], last: pairs[index + 1], scalar: scalar, text: text))
            }
            slot.pointee.count = store.rows.count
        }
        return valid ? 0 : 3
    }

    struct Row: Equatable {
        let first, last: UInt32
        let scalar: Int32
        let text: NSData
        var bytes: UnsafeBufferPointer<UInt8> { .init(start: text.bytes.assumingMemoryBound(to: UInt8.self), count: text.length - 1) }
        func format(into buffer: UnsafeMutableBufferPointer<UInt8>) -> Int {
            CodepointMapping.format(UInt64(first) | UInt64(last) << 32, scalar: scalar, value: bytes, into: buffer)
        }
    }

    final class Store {
        var rows: [Row]
        init(_ rows: [Row] = []) { self.rows = rows }
        static func borrow(_ owner: UnsafeMutableRawPointer) -> Store { Unmanaged<Store>.fromOpaque(owner).takeUnretainedValue() }
    }

    static func format(_ bounds: UInt64, scalar: Int32, value: UnsafeBufferPointer<UInt8>,
                       into buffer: UnsafeMutableBufferPointer<UInt8>) -> Int {
        let first = UInt32(truncatingIfNeeded: bounds)
        let last = UInt32(truncatingIfNeeded: bounds >> 32)
        func point(_ value: UInt32) -> String {
            let digits = String(value, radix: 16, uppercase: true)
            return "U+" + String(repeating: "0", count: max(0, 4 - digits.utf8.count)) + digits
        }
        var prefix = point(first)
        if first != last { prefix += "-" + point(last) }
        prefix += "="
        if scalar >= 0 { prefix += point(UInt32(scalar)) }
        let size = prefix.utf8.count + (scalar < 0 ? value.count : 0)
        guard size <= buffer.count else { return -1 }
        let start = buffer.baseAddress!
        var offset = 0
        for byte in prefix.utf8 { start[offset] = byte; offset += 1 }
        if scalar < 0 && value.count > 0 { start.advanced(by: offset).update(from: value.baseAddress!, count: value.count) }
        return size
    }
}

nonisolated func releaseConfigurationMappings(_ owner: UnsafeMutableRawPointer) {
    Unmanaged<CodepointMapping.Store>.fromOpaque(owner).release()
}
