import Foundation
import GhosttyKit

/// Captures from the former OSC suite. Recheck the borrowed bytes as well as
/// the dispatch tag: a valid command with an invalid range can corrupt a title,
/// a clipboard transfer or the following command.
enum OSCRegression {
    private struct Vector: Decodable {
        let name: String
        let input: String?
        let base64: Data?
        let repeatAt, repetitions: Int?
        let allocate, colors, sentinel: Bool?
        let limit: UInt?
        let selector: UInt16
        let kind, action: UInt8
        let fields: [Int]
        let captured: Int
        let offset: Int?
        let payload: Data?

        func run() throws {
            var bytes = Array(base64 ?? Data((input ?? "").utf8))
            if let index = repeatAt, let repetitions {
                bytes.insert(contentsOf: repeatElement(bytes[index], count: repetitions - 1), at: index)
            }
            var expected = Array(payload ?? Data())
            if let offset {
                let length = captured - (sentinel == true ? 1 : 0)
                expected = Array(bytes[offset..<(offset + length)])
                if sentinel == true { expected.append(0) }
            }
            for chunk in Set([1, 7, max(1, bytes.count)]).sorted() {
                var storage = OSCStorage()
                storage.selector = OSCReceiver.start
                storage.max_allocating_bytes = limit ?? 8_388_608
                storage.native_colors = colors ?? false
                var callbacks = ghostty_osc_callbacks_s(warn: { _, _, _, _ in }, debug_iterm: true)
                try withUnsafeMutablePointer(to: &storage) { pointer in
                    defer { OSCReceiver.reset(pointer, keepColorCache: false) }
                    let receiver = OSCReceiver(pointer, allowsAllocation: allocate ?? false, callbacks: &callbacks)
                    bytes.withUnsafeBufferPointer { buffer in
                        for start in stride(from: 0, to: buffer.count, by: chunk) {
                            receiver.consume(.init(rebasing: buffer[start..<min(start + chunk, buffer.count)]),
                                             limit: pointer.pointee.max_allocating_bytes)
                        }
                    }
                    let command = receiver.completed(debugITerm: true)
                    var value = command.value
                    let dispatched = receiver.streamAction(command, value: &value)
                    let result = [command.firstStart, command.firstCount, command.secondStart, command.secondCount, value, command.extra]
                    let actual = UnsafeBufferPointer(start: receiver.buffer, count: pointer.pointee.count)
                    try check(selector == pointer.pointee.selector && kind == command.kind.rawValue &&
                              action == dispatched.rawValue && fields == result && actual.elementsEqual(expected),
                              "\(name) chunk \(chunk) got \(pointer.pointee.selector) \(command.kind) \(dispatched) \(result) " +
                              "\(actual.count) bytes, expected \(selector) \(kind) \(action) \(fields) \(expected.count) bytes")
                }
            }
        }
    }

    private static func checkEncoding() throws {
        for (bytes, valid) in [
            (Array("Hello world!".utf8), true), (Array("安全的ユニコード☀️".utf8), true),
            (Array("No linebreaks\nallowed".utf8), false), (Array("\u{07}no bells".utf8), false),
            (Array("\u{1b}]9;no OSCs\u{1b}\\\u{1b}[m".utf8), false), ([UInt8(0x9f)], false),
            ([0xc2, 0x9f], false), ([0xe2, 0x82], false), ([0x7f], false)
        ] {
            let safe = bytes.withUnsafeBufferPointer { isOSCSafeUTF8($0.baseAddress!, $0.count) }
            try check(safe == valid, "OSC UTF-8 validation for \(bytes)")
        }
        for (metadata, encoded) in [("e=<: e = 1 :e=0", true), ("e=invalid:e=1", false), ("e=0:e=1", false)] {
            let value = Array(metadata.utf8).withUnsafeBufferPointer { isKittyNotificationEncoded($0.baseAddress!, $0.count) }
            try check(value == encoded, "OSC 99 encoding for \(metadata)")
        }
    }

    static func run(_ directory: URL) throws {
        try checkEncoding()
        let data = try Data(contentsOf: directory.appendingPathComponent("osc.json"))
        let cases = try JSONDecoder().decode([Vector].self, from: data)
        try check(cases.count == 310, "OSC corpus changed")
        var failures = [String]()
        for item in cases {
            do { try item.run() } catch { failures.append(String(describing: error)) }
        }
        try check(failures.isEmpty, "\(failures.count) OSC mismatches\n" + failures.joined(separator: "\n"))
        try checkCaptureLifetime()
        print("Checked \(cases.count) OSC commands and their fragmented variants")
    }

    private static func checkCaptureLifetime() throws {
        var storage = OSCStorage()
        storage.selector = OSCReceiver.start
        var callbacks = ghostty_osc_callbacks_s(warn: { _, _, _, _ in }, debug_iterm: false)
        try withUnsafeMutablePointer(to: &storage) { state in
            defer { OSCReceiver.reset(state, keepColorCache: false) }
            let receiving = OSCReceiver(state, allowsAllocation: true, callbacks: &callbacks)
            let payload = Array("52;c;".utf8) + [UInt8](repeating: 120, count: OSCReceiver.fixedCapacity - 2)
            payload.withUnsafeBufferPointer { receiving.consume($0, limit: 8388608) }
            try check(state.pointee.heap != nil, "sentinel space must survive allocator handoff")
            let finishing = OSCReceiver(state, allowsAllocation: state.pointee.heap != nil, callbacks: &callbacks)
            let command = finishing.completed(debugITerm: false)
            try check(command.kind == .clipboard && command.firstCount == payload.count - 5, "allocator handoff")
            OSCReceiver.reset(state, keepColorCache: false)
            try check(state.pointee.heap == nil, "capture leak")
            Array("2;next title".utf8).withUnsafeBufferPointer { receiving.consume($0, limit: 8388608) }
            try check(receiving.completed(debugITerm: false).kind == .title, "reused capture")
        }
    }
}
