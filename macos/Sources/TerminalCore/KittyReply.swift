/// Kitty replies preserve field order and carry the opaque status text verbatim.
nonisolated extension KittyReplyFields {
    func write(message: UnsafeBufferPointer<UInt8>, context: UnsafeMutableRawPointer, sink: TerminalKeySink) -> Bool {
        guard id != 0 || image_number != 0 else { return true }
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 128) { bytes in
            var writer = TerminalReportWriter(bytes: bytes)
            writer.literal("\u{1B}_G")
            func field(_ key: UInt8, _ value: UInt32) {
                guard value != 0 else { return }
                if writer.count > 3 { writer.append(UInt8(ascii: ",")) }
                writer.append(key)
                writer.append(UInt8(ascii: "="))
                writer.decimal(Int64(value))
            }
            field(UInt8(ascii: "i"), id)
            field(UInt8(ascii: "I"), image_number)
            field(UInt8(ascii: "p"), placement_id)
            field(UInt8(ascii: "r"), frame)
            writer.append(UInt8(ascii: ";"))
            if message.count <= bytes.count - writer.count - 2 {
                if let source = message.baseAddress {
                    (bytes.baseAddress! + writer.count).update(from: source, count: message.count)
                    writer.count += message.count
                }
            } else {
                guard sink(context, bytes.baseAddress!, writer.count),
                      sink(context, message.baseAddress!, message.count) else { return false }
                writer.count = 0
            }
            writer.literal("\u{1B}\\")
            return sink(context, bytes.baseAddress!, writer.count)
        }
    }
}
