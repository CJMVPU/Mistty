import Foundation

/// Both CLI output and the settings display consume the same configuration entries.
nonisolated final class ConfigurationOutput {
    private var buffer = Data()
    private let capacity: Int
    private let destination: (Data) throws -> Void

    init(capacity: Int, write: @escaping (Data) throws -> Void) {
        self.capacity = capacity
        destination = write
    }

    func append(_ bytes: some Collection<UInt8>) throws {
        let drain = bytes.count > capacity - buffer.count
        buffer.append(contentsOf: bytes)
        if drain { try flush() }
    }

    func entry(_ name: String, value: some Collection<UInt8>) throws {
        try append(name.utf8)
        try append(" = ".utf8)
        try append(value)
        try append(CollectionOfOne(10))
    }

    func flush() throws {
        guard !buffer.isEmpty else { return }
        try destination(buffer)
        buffer.removeAll(keepingCapacity: true)
    }
}
