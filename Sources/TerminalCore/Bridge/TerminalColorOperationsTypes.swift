nonisolated func applyTerminalColors(
    _ state: UnsafeMutablePointer<TerminalColorBatchStorage>, _ code: UInt16,
    _ depth: UInt8, _ bell: Bool, _ words: UnsafePointer<UInt64>, _ count: Int
) -> Bool {
    var batch = TerminalColorOperations(state: state, kitty: code == 21, depth: depth, bell: bell)
    return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 64) { buffer in
        let fields = UnsafeMutableBufferPointer(rebasing: buffer[48...])
        return batch.apply(.init(start: words, count: count), buffer: .init(rebasing: buffer[..<48]), fields: fields)
    }
}
