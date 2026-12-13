import GhosttyKit

typealias OSCStorage = ghostty_osc_capture_s
typealias OSCColorStorage = ghostty_osc_color_batch_s
typealias OSCRawColorSink = ghostty_osc_color_raw_sink_s

extension OSCReceiver {
    nonisolated init(
        _ state: UnsafeMutablePointer<OSCStorage>, allowsAllocation: Bool, callbacks: UnsafePointer<ghostty_osc_callbacks_s>
    ) {
        let offset = MemoryLayout<OSCStorage>.offset(of: \.fixed)!
        let fixed = (UnsafeMutableRawPointer(state) + offset).assumingMemoryBound(to: UInt8.self)
        self.init(state: state, fixed: fixed, allowsAllocation: allowsAllocation, warnings: callbacks.pointee.warn!)
    }
}

nonisolated extension OSCReceiver {
    func completed(debugITerm: Bool) -> OSCTextResult {
        var result = finish(debugITerm: debugITerm)
        if state.pointee.native_colors && (result.kind == .color || result.kind == .kittyColor) {
            let selector = state.pointee.selector
            let data = UnsafeBufferPointer(start: buffer, count: state.pointee.count)
            let valid = OSCColors.decode(selector, bytes: data, batch: &state.pointee.colors, raw: nil, warnings: warnings)
            if !valid && result.kind == .kittyColor {
                state.pointee.selector = OSCReceiver.invalid
                result = .init(.invalid)
            }
        }
        return result
    }
}
