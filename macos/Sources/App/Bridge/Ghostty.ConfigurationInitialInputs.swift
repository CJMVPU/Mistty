import Darwin
import Foundation
import GhosttyKit

nonisolated final class ConfigurationInitialInputs {
    struct Row: Equatable {
        let path: Bool
        let spelling, decoded: NSData
        var spelledBytes: UnsafeBufferPointer<UInt8> { Self.bytes(spelling) }
        static func bytes(_ data: NSData) -> UnsafeBufferPointer<UInt8> {
            .init(start: data.bytes.assumingMemoryBound(to: UInt8.self), count: data.length - 1)
        }
        static func == (lhs: Self, rhs: Self) -> Bool { lhs.path == rhs.path && lhs.spelling == rhs.spelling }
    }
    var rows: [Row]
    init(_ rows: [Row] = []) { self.rows = rows }
    static func borrow(_ owner: UnsafeMutableRawPointer) -> ConfigurationInitialInputs { Unmanaged<Self>.fromOpaque(owner).takeUnretainedValue() }

    static func assign(_ input: UnsafeBufferPointer<UInt8>, into slot: UnsafeMutablePointer<ghostty_config_sources_field_s>) -> Int32 {
        if input.isEmpty {
            if let owner = slot.pointee.owner { releaseInitialInputs(owner) }
            slot.pointee = .init()
            return 0
        }
        let colon = input.firstIndex(of: 58) ?? input.count
        let tag = input[ConfigurationFields(bytes: input).trim(0..<colon)]
        let path = tag.elementsEqual("path".utf8)
        let literal = input[(path || tag.elementsEqual("raw".utf8) ? min(input.count, colon + 1) : 0)...]
        let spelling = Data(Array(literal) + [0]) as NSData
        var decoded = spelling
        if literal.contains(92) {
            let bytes: [UInt8]
            do {
                bytes = try ConfigurationFields(bytes: .init(rebasing: literal)).literalBytes()
            } catch ConfigurationFields.Failure.invalid {
                return 12
            } catch { return 11 }
            decoded = Data(bytes + [0]) as NSData
        }
        let store: ConfigurationInitialInputs
        if let owner = slot.pointee.owner { store = borrow(owner) } else {
            store = .init()
            slot.pointee.owner = Unmanaged.passRetained(store).toOpaque()
        }
        store.rows.append(.init(path: path, spelling: spelling, decoded: decoded))
        slot.pointee.count = store.rows.count
        return 0
    }
}

nonisolated func releaseInitialInputs(_ owner: UnsafeMutableRawPointer) {
    Unmanaged<ConfigurationInitialInputs>.fromOpaque(owner).release()
}

nonisolated func getInitialInput(_ owner: UnsafeMutableRawPointer, _ index: Int, _ out: UnsafeMutablePointer<ghostty_config_input_s>) {
    let row = ConfigurationInitialInputs.borrow(owner).rows[index]
    let bytes = ConfigurationInitialInputs.Row.bytes(row.decoded), spelling = row.spelledBytes
    out.pointee = .init(bytes: bytes.baseAddress, count: bytes.count, path: row.path,
                        spelling: UnsafeRawPointer(spelling.baseAddress!).assumingMemoryBound(to: CChar.self), spelling_len: spelling.count)
}

nonisolated extension ghostty_config_boundaries_s {
    var values: UnsafeBufferPointer<UInt32> {
        if let points { return .init(start: points, count: count) }
        return .init(start: defaults, count: default_count)
    }

    mutating func assign(_ input: UnsafeBufferPointer<UInt8>) -> Int32 {
        if input.isEmpty { free(points); points = nil; count = 0; return 0 }
        var reader = ConfigurationFields(bytes: input)
        var result: [UInt32] = [0]
        do {
            while reader.index < input.count {
                let begin = reader.index
                while reader.index < input.count && input[reader.index] != 92 { reader.index += 1 }
                if begin != reader.index {
                    guard let text = String(validating: input[begin..<reader.index], as: UTF8.self) else { return 3 }
                    result.append(contentsOf: text.unicodeScalars.map(\.value))
                }
                if reader.index == input.count { break }
                reader.index += 1
                result.append(try reader.escape(limit: input.count).0)
            }
        } catch { return 3 }
        guard let storage = malloc(result.count * MemoryLayout<UInt32>.stride)?.assumingMemoryBound(to: UInt32.self) else { return 7 }
        result.withUnsafeBufferPointer { storage.initialize(from: $0.baseAddress!, count: $0.count) }
        free(points)
        points = storage
        count = result.count
        return 0
    }

    func formatted(limit: Int = 4096) -> [UInt8] {
        var result: [UInt8] = []
        for point in values.dropFirst() {
            guard let scalar = Unicode.Scalar(point) else { continue }
            let bytes = String(scalar).utf8
            if bytes.count > limit - result.count { break }
            result.append(contentsOf: bytes)
        }
        return result
    }
}
