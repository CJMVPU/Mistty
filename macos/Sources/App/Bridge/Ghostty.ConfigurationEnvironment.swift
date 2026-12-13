import Foundation
import GhosttyKit

/// Overrides keep insertion order for display and process launch. Matching is bytewise
/// and independent of the order in which the keys were assigned.
nonisolated final class ConfigurationEnvironment {
    struct Entry {
        let key, value: NSData
        var bytes: (key: UnsafeBufferPointer<UInt8>, value: UnsafeBufferPointer<UInt8>) {
            func borrow(_ data: NSData) -> UnsafeBufferPointer<UInt8> {
                .init(start: data.bytes.assumingMemoryBound(to: UInt8.self), count: data.length - 1)
            }
            return (borrow(key), borrow(value))
        }
    }
    var entries: [Entry]
    init(_ entries: [Entry] = []) { self.entries = entries }

    static func borrow(_ owner: UnsafeMutableRawPointer) -> ConfigurationEnvironment { Unmanaged<Self>.fromOpaque(owner).takeUnretainedValue() }

    static func assign(_ bytes: UnsafeBufferPointer<UInt8>, into slot: UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> Int32 {
        if bytes.isEmpty {
            if let owner = slot.pointee { releaseConfigurationEnvironment(owner) }
            slot.pointee = nil
            return 0
        }
        guard let equal = bytes.firstIndex(of: 61) else { return 2 }
        func trim(_ bytes: Slice<UnsafeBufferPointer<UInt8>>) -> Slice<UnsafeBufferPointer<UInt8>> {
            var first = bytes.startIndex, end = bytes.endIndex
            func whitespace(_ byte: UInt8) -> Bool { byte == 32 || (9...13).contains(byte) }
            while first < end && whitespace(bytes[first]) { first += 1 }
            while first < end && whitespace(bytes[end - 1]) { end -= 1 }
            return bytes[first..<end]
        }
        let key = trim(bytes[..<equal]), value = trim(bytes[(equal + 1)...])
        let list: ConfigurationEnvironment
        if let owner = slot.pointee {
            list = borrow(owner)
        } else {
            guard !value.isEmpty else { return 0 }
            list = .init()
            slot.pointee = Unmanaged.passRetained(list).toOpaque()
        }
        let index = list.entries.firstIndex { $0.bytes.key.elementsEqual(key) }
        if value.isEmpty {
            if let index { list.entries.remove(at: index) }
            if list.entries.isEmpty, let owner = slot.pointee { releaseConfigurationEnvironment(owner); slot.pointee = nil }
        } else {
            let entry = Entry(key: Data(Array(key) + [0]) as NSData, value: Data(Array(value) + [0]) as NSData)
            if let index { list.entries[index] = entry } else { list.entries.append(entry) }
        }
        return 0
    }
}

nonisolated func releaseConfigurationEnvironment(_ owner: UnsafeMutableRawPointer) {
    Unmanaged<ConfigurationEnvironment>.fromOpaque(owner).release()
}

nonisolated func getConfigurationEnvironment(_ owner: UnsafeMutableRawPointer, _ index: Int, _ output: UnsafeMutablePointer<ghostty_launch_variable_s>) {
    let (key, value) = ConfigurationEnvironment.borrow(owner).entries[index].bytes
    output.pointee = .init(key: .init(bytes: key.baseAddress, count: key.count), value: .init(bytes: value.baseAddress, count: value.count))
}

nonisolated func equalConfigurationEnvironments(_ left: UnsafeMutableRawPointer?, _ right: UnsafeMutableRawPointer?) -> Bool {
    if left == right { return true }
    guard let left, let right else { return false }
    let a = ConfigurationEnvironment.borrow(left).entries, b = ConfigurationEnvironment.borrow(right).entries
    return a.count == b.count && a.allSatisfy { entry in b.contains { $0.key == entry.key && $0.value == entry.value } }
}
