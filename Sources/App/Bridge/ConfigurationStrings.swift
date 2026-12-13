/// Ordered byte sequences. A style inherits the regular family through
/// array copy-on-write, preserving non-Unicode names and independent overrides.
nonisolated struct ConfigurationStrings: Equatable {
    private(set) var items = [[UInt8]]()

    mutating func append(_ value: UnsafeBufferPointer<UInt8>, replacing: Bool) {
        if replacing { items.removeAll(keepingCapacity: true) }
        items.append(Array(value))
    }
}
