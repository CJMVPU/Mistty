import GhosttyKit

typealias VTHeader = ghostty_vt_header_s
typealias VTToken = ghostty_vt_token_s

public nonisolated func readVTInput(
    _ header: UnsafeMutablePointer<ghostty_vt_header_s>, _ bytes: UnsafePointer<UInt8>, _ count: Int,
    _ mode: UInt8, _ token: UnsafeMutablePointer<ghostty_vt_token_s>
) -> Int {
    VTInputDecoder(header: header, token: token).read(bytes, count: count, mode: .init(rawValue: mode)!)
}

typealias VTShortCommand = ghostty_vt_short_command_s
typealias VTBatchItem = ghostty_vt_item_s

public nonisolated func readVTInputBatch(
    _ header: UnsafeMutablePointer<ghostty_vt_header_s>, _ bytes: UnsafePointer<UInt8>, _ count: Int,
    _ token: UnsafeMutablePointer<ghostty_vt_token_s>, _ items: UnsafeMutablePointer<ghostty_vt_item_s>,
    _ text: UnsafeMutablePointer<UInt32>
) -> Int {
    if header.pointee.state == VTStateMachine.State.ground.rawValue {
        let end = VTCommandBatch.read(bytes, count: count, header: header, token: token, items: items, text: text)
        if end > 0 { return end }
    }
    token.pointee.short_count = 0
    return VTInputDecoder(header: header, token: token).read(bytes, count: count, mode: .bulkStream)
}
