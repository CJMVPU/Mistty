import Foundation
import OSLog

nonisolated struct OpenTypeFeature: Equatable {
    let tag: String
    let value: UInt32

    private static let logger = Logger(subsystem: "Mistty", category: "font_shaper")
    enum Failure: Error { case nonASCIITag }

    /// Invalid entries end at their comma. Following entries may still apply.
    static func read(_ bytes: UnsafeBufferPointer<UInt8>, into output: inout [Self]) throws {
        var rest = bytes[...]
        while !rest.isEmpty {
            let end = rest.firstIndex(of: 44) ?? rest.endIndex
            let part = rest[..<end]
            if let entry = try parse(part) {
                output.append(entry)
            } else {
                let setting = String(bytes: part, encoding: .utf8) ?? "<invalid UTF-8>"
                logger.warning("failed to parse font feature setting: \(setting, privacy: .public)")
            }
            rest = end == rest.endIndex ? rest[end...] : rest[(end + 1)...]
        }
    }

    private static func parse(_ input: Slice<UnsafeBufferPointer<UInt8>>) throws -> Self? {
        func space(_ byte: UInt8) -> Bool { byte == 32 || byte == 9 }
        func quote(_ byte: UInt8) -> Bool { byte == 34 || byte == 39 }
        var bytes = input.drop(while: space)
        guard let first = bytes.first else { return nil }
        let prefix: UInt32? = first == 43 ? 1 : (first == 45 ? 0 : nil)
        if prefix != nil { bytes = bytes.dropFirst() }

        // Quotes are permitted between tag bytes as well as around the tag.
        var tag: [UInt8] = []
        while tag.count < 4, let byte = bytes.popFirst() {
            if !quote(byte) { tag.append(byte) }
        }
        guard tag.count == 4 else { return nil }
        while let byte = bytes.first, space(byte) || quote(byte) || (byte == 61 && prefix == nil) {
            bytes = bytes.dropFirst()
        }

        let value: UInt32
        if bytes.isEmpty {
            value = prefix ?? 1
        } else if prefix != nil {
            return nil
        } else if let first = bytes.first, (48...57).contains(first) {
            var number: UInt32 = 0
            for digit in bytes {
                guard (48...57).contains(digit) else { return nil }
                let (base, overflow) = number.multipliedReportingOverflow(by: 10)
                guard !overflow else { return nil }
                number = base &+ UInt32(digit - 48)
            }
            value = number
        } else {
            while let last = bytes.last, space(last) { bytes = bytes.dropLast() }
            switch String(bytes: bytes, encoding: .ascii)?.lowercased() {
            case "on": value = 1
            case "off": value = 0
            default: return nil
            }
        }
        guard let name = String(bytes: tag, encoding: .ascii) else { throw Failure.nonASCIITag }
        return .init(tag: name, value: value)
    }
}
