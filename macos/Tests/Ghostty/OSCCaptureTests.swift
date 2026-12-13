import GhosttyKit
import Testing
@testable import Ghostty

struct OSCCaptureTests {
    @Test func sessionOwnsPartialUTF8CSIAndUnterminatedClipboardData() {
        var state = SessionDecoder()
        _ = stepTerminalUTF8(&state.utf8State, 0xe6)
        #expect(state.utf8State != 0)
        _ = stepTerminalUTF8(&state.utf8State, 0xbc)
        let value = stepTerminalUTF8(&state.utf8State, 0xa2)
        #expect(value == 0x6f22 && state.utf8State == 0)
        var token = VTToken()
        for byte in "\u{1b}[12".utf8 {
            var input = byte
            _ = readVTInput(&state.header, &input, 1, VTInputDecoder.Mode.parser.rawValue, &token)
        }
        #expect(state.header.state == VTStateMachine.State.csiParam.rawValue)
        var callbacks = ghostty_osc_callbacks_s()
        callbacks.warn = { _, _, _, _ in }
        withUnsafeMutablePointer(to: &state.capture) { capture in
            let receiver = OSCReceiver(capture, allowsAllocation: true, callbacks: &callbacks)
            Array(("52;c;" + String(repeating: "A", count: 3000)).utf8).withUnsafeBufferPointer {
                receiver.consume($0, limit: capture.pointee.max_allocating_bytes)
            }
            #expect(capture.pointee.heap != nil)
            #expect(capture.pointee.max_allocating_bytes == 8 * 1024 * 1024)
            OSCReceiver.reset(capture, keepColorCache: false)
            #expect(capture.pointee.heap == nil && capture.pointee.capacity == 0)
        }
    }

    @Test func initialAllocationFailureUsesMovableInlineStorage() {
        var storage = OSCStorage()
        storage.selector = OSCReceiver.start
        var callbacks = ghostty_osc_callbacks_s()
        callbacks.warn = { _, _, _, _ in }
        withUnsafeMutablePointer(to: &storage) { state in
            var receiver = OSCReceiver(state, allowsAllocation: true, callbacks: &callbacks)
            receiver.resize = { _, _ in nil }
            Array("52;c;hello".utf8).withUnsafeBufferPointer { receiver.consume($0, limit: 8192) }
            #expect(state.pointee.heap == nil)
            #expect(receiver.finish(debugITerm: false).kind == .clipboard)
            #expect(state.pointee.count == 8)
            OSCReceiver.reset(state, keepColorCache: false)
        }
    }

    @Test func failedReallocationPreservesBytesUntilReset() {
        var storage = OSCStorage()
        storage.selector = OSCReceiver.start
        var callbacks = ghostty_osc_callbacks_s()
        callbacks.warn = { _, _, _, _ in }
        withUnsafeMutablePointer(to: &storage) { state in
            var receiver = OSCReceiver(state, allowsAllocation: true, callbacks: &callbacks)
            let bytes = Array("52;".utf8) + Array(repeating: UInt8(97), count: OSCReceiver.fixedCapacity)
            bytes.withUnsafeBufferPointer { receiver.consume($0, limit: 8192) }
            let original = state.pointee.heap
            #expect(original != nil)
            receiver.resize = { _, _ in nil }
            #expect(!receiver.terminate())
            #expect(state.pointee.selector == OSCReceiver.invalid)
            #expect(state.pointee.heap == original)
            #expect(state.pointee.count == OSCReceiver.fixedCapacity)
            #expect(receiver.buffer[state.pointee.count - 1] == 97)
            OSCReceiver.reset(state, keepColorCache: false)
            #expect(state.pointee.heap == nil)
            #expect(state.pointee.selector == OSCReceiver.start)
        }
    }
}
