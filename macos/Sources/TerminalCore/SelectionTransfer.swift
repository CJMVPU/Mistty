import Foundation

nonisolated enum SelectionTransfer {
    /// OSC 52 accepts missing final padding, but never whitespace or invalid symbols.
    static func decode(_ encoded: [UInt8]) -> Data? {
        var data = Data(count: encoded.count / 4 * 3 + 3)
        let count = data.withUnsafeMutableBytes { output in
            encoded.withUnsafeBufferPointer { input in
                var carry: UInt32 = 0
                return TerminalBase64.decode(input, into: output.bindMemory(to: UInt8.self), policy: .selection, carry: &carry)
            }
        }
        guard let count else { return nil }
        data.count = count
        return data
    }

    static func reply(_ data: Data, selector: UInt8) -> Data {
        var result = Data([0x1b, 0x5d, 0x35, 0x32, 0x3b, selector, 0x3b])
        result.append(data.base64EncodedData())
        result.append(contentsOf: [0x1b, 0x5c])
        return result
    }
}
