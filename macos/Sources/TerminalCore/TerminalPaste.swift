// Bracketed paste permits line feeds but must still reject an embedded closing fence.
nonisolated func terminalPasteIsSafe(_ data: UnsafePointer<UInt8>, _ count: Int, _ bracketed: Bool) -> Bool {
    let fence: StaticString = "\u{1B}[201~"
    for index in 0..<count {
        let byte = data[index]
        if byte == 10 && !bracketed { return false }
        if byte == 27 && count - index >= fence.utf8CodeUnitCount {
            let end = fence.utf8Start
            var offset = 1
            while offset < fence.utf8CodeUnitCount && data[index + offset] == end[offset] {
                offset += 1
            }
            if offset == fence.utf8CodeUnitCount { return false }
        }
    }
    return true
}

/// Copy straight into the single queued PTY write or the current writer buffer.
/// The control bytes match xterm's text insertion rules for both paste modes.
private nonisolated func copyTerminalPaste(
    _ source: UnsafePointer<UInt8>, _ output: UnsafeMutablePointer<UInt8>, _ count: Int, _ bracketed: Bool
) {
    for index in 0..<count {
        let byte = source[index]
        switch byte {
        case 0, 3, 4, 5, 8, 15, 17...19, 21...23, 26...28, 127:
            output[index] = 32
        case 10 where !bracketed:
            output[index] = 13
        default:
            output[index] = byte
        }
    }
}

/// A single owned PTY write includes both bracket fences, even for a large paste.
nonisolated struct TerminalPasteFrame {
    let bytes: UnsafeBufferPointer<UInt8>
    let bracketed: Bool
    private static let prefix: StaticString = "\u{1b}[200~"
    private static let suffix: StaticString = "\u{1b}[201~"
    var count: Int { bytes.count + (bracketed ? Self.prefix.utf8CodeUnitCount + Self.suffix.utf8CodeUnitCount : 0) }

    func write(to output: UnsafeMutablePointer<UInt8>) {
        var payload = output
        if bracketed {
            output.update(from: Self.prefix.utf8Start, count: Self.prefix.utf8CodeUnitCount)
            payload += Self.prefix.utf8CodeUnitCount
        }
        if let start = bytes.baseAddress { copyTerminalPaste(start, payload, bytes.count, bracketed) }
        if bracketed { (payload + bytes.count).update(from: Self.suffix.utf8Start, count: Self.suffix.utf8CodeUnitCount) }
    }
}
