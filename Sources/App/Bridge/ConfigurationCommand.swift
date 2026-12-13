/// Preserve exact argv boundaries and non-UTF-8 bytes through reload and replay.
nonisolated extension LaunchCommand {
    mutating func assign(_ bytes: UnsafeBufferPointer<UInt8>) -> OptionAssignment {
        guard !bytes.isEmpty else { self = .unset; return .success }
        guard let (direct, ranges) = configurationCommandRanges(bytes) else { return .valueRequired }
        self = direct ? .direct(ranges.map { Array(bytes[$0]) }) : .shell(Array(bytes[ranges[0]]))
        return .success
    }

    var formattedBytes: [UInt8]? {
        switch self {
        case .unset: return []
        case .shell(let bytes): return bytes
        case .direct(let words):
            var text = Array("direct:".utf8)
            for (index, word) in words.enumerated() {
                if index > 0 { text.append(32) }
                guard text.count + word.count < 4096 else { return nil }
                text.append(contentsOf: word)
            }
            return text
        }
    }
}
