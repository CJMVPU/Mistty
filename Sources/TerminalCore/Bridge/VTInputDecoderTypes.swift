public nonisolated func readVTInput(
    _ header: UnsafeMutablePointer<VTHeader>, _ bytes: UnsafePointer<UInt8>, _ count: Int,
    _ mode: UInt8, _ token: UnsafeMutablePointer<VTToken>
) -> Int {
    VTInputDecoder(header: header, token: token).read(bytes, count: count, mode: .init(rawValue: mode)!)
}

public nonisolated func readVTInputBatch(
    _ header: UnsafeMutablePointer<VTHeader>, _ bytes: UnsafePointer<UInt8>, _ count: Int,
    _ token: UnsafeMutablePointer<VTToken>, _ items: UnsafeMutablePointer<VTBatchItem>,
    _ text: UnsafeMutablePointer<UInt32>
) -> Int {
    if header.pointee.state == VTStateMachine.State.ground.rawValue {
        let end = VTCommandBatch.read(bytes, count: count, header: header, token: token, items: items, text: text)
        if end > 0 { return end }
    }
    token.pointee.short_count = 0
    return VTInputDecoder(header: header, token: token).read(bytes, count: count, mode: .bulkStream)
}
