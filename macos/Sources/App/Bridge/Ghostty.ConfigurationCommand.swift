import Darwin
import GhosttyKit

/// A configuration generation owns either its NUL-terminated expression or a single
/// allocation containing both the argument spans and their NUL-terminated bytes.
nonisolated extension ghostty_launch_command_s {
    mutating func release() {
        free(UnsafeMutablePointer(mutating: shell))
        free(UnsafeMutablePointer(mutating: arguments))
        self = .init()
    }

    mutating func replace(with source: Self) -> Bool {
        var new = Self()
        if let shell = source.shell {
            guard let storage = malloc(source.shell_len + 1)?.bindMemory(to: CChar.self, capacity: source.shell_len + 1) else { return false }
            storage.initialize(from: shell, count: source.shell_len)
            storage[source.shell_len] = 0
            new.shell = UnsafePointer(storage)
            new.shell_len = source.shell_len
        } else if let argv = source.arguments {
            let words = UnsafeBufferPointer(start: argv, count: source.count)
            let header = max(1, words.count) * MemoryLayout<ghostty_launch_arg_s>.stride
            let size = words.reduce(header) { $0 + $1.count + 1 }
            guard let memory = malloc(size) else { return false }
            let entries = memory.bindMemory(to: ghostty_launch_arg_s.self, capacity: max(1, words.count))
            var destination = (memory + header).bindMemory(to: UInt8.self, capacity: size - header)
            for (index, word) in words.enumerated() {
                if word.count > 0 { destination.initialize(from: word.bytes, count: word.count) }
                destination[word.count] = 0
                entries[index] = .init(bytes: UnsafePointer(destination), count: word.count)
                destination += word.count + 1
            }
            new.arguments = UnsafePointer(entries)
            new.count = source.count
        }
        release()
        self = new
        return true
    }

    mutating func assign(_ bytes: UnsafeBufferPointer<UInt8>) -> Int32 {
        guard !bytes.isEmpty else { release(); return 0 }
        guard let (direct, ranges) = configurationCommandRanges(bytes) else { return 2 }
        if direct {
            let words = ranges.map { ghostty_launch_arg_s(bytes: bytes.baseAddress! + $0.lowerBound, count: $0.count) }
            return words.withUnsafeBufferPointer {
                replace(with: .init(shell: nil, shell_len: 0, arguments: $0.baseAddress, count: $0.count)) ? 0 : 7
            }
        }
        let shell = ranges[0]
        let address = UnsafeRawPointer(bytes.baseAddress! + shell.lowerBound).assumingMemoryBound(to: CChar.self)
        return replace(with: .init(shell: address, shell_len: shell.count, arguments: nil, count: 0)) ? 0 : 7
    }

    var formattedBytes: [UInt8]? {
        if let shell { return Array(UnsafeRawBufferPointer(start: shell, count: shell_len)) }
        guard let arguments else { return [] }
        var text = Array("direct:".utf8)
        for (index, word) in UnsafeBufferPointer(start: arguments, count: count).enumerated() {
            if index > 0 { text.append(32) }
            guard text.count + word.count < 4096 else { return nil }
            text.append(contentsOf: UnsafeBufferPointer(start: word.bytes, count: word.count))
        }
        return text
    }

    func matches(_ other: Self) -> Bool {
        if let shell {
            return other.shell != nil && shell_len == other.shell_len && memcmp(shell, other.shell, shell_len) == 0
        }
        guard other.shell == nil, (arguments == nil) == (other.arguments == nil), count == other.count else { return false }
        for index in 0..<count {
            let a = arguments[index], b = other.arguments[index]
            if a.count != b.count || memcmp(a.bytes, b.bytes, a.count) != 0 { return false }
        }
        return true
    }
}
