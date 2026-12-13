import Foundation

/// Byte-for-byte packets captured before retiring the standalone event adapters.
enum KeyboardRegression {
    private struct Example: Decodable {
        let name, kind: String
        let values: [Int64]
        let input, expected: Data

        func verify() throws {
            let v = values
            var output = [UInt8](repeating: 0, count: 64)
            var packet = Data()
            try input.withUnsafeBytes { raw in
                let text = raw.bindMemory(to: UInt8.self)
                switch kind {
                case "key":
                    let key = TerminalKeyInput(terminalModes: UInt64(v[0]), key: UInt32(v[1]), base: UInt32(v[2]),
                                               unshifted: UInt32(v[3]), modifiers: UInt16(v[4]), consumed: UInt16(v[5]),
                                               action: UInt8(v[6]), optionAsAlt: UInt8(v[7]), kittyFlags: UInt8(v[8]),
                                               composing: v[9] != 0, modifyOtherKeys: v[10] != 0, text: text)
                    let sent = key.withPacket { packet = Data($0) }
                    try check(sent == !expected.isEmpty, name)
                case "ctrl":
                    let control = terminalControlKey(UInt32(v[0]), text.baseAddress, text.count, UInt32(v[1]), UInt16(v[2]))
                    try check(control == v[3], name)
                case "kitty":
                    func code(_ index: Int) -> UInt32? { UInt32(v[index]) == .max ? nil : UInt32(v[index]) }
                    let report = KittyKeyReport(key: UInt32(v[0]), shifted: code(1), base: code(2),
                                                final: UInt8(v[3]), modifiers: UInt8(v[4]), event: UInt8(v[5]))
                    let ok = report.encode(text: text) { packet.append($0, count: $1); return true }
                    try check(ok, name)
                case "mouse":
                    let count = encodeTerminalMouse(UInt8(v[0]), UInt8(v[1]), Int32(v[2]), UInt8(v[3]), Int32(v[4]), Int32(v[5]), &output)
                    packet = Data(output.prefix(count))
                case "tracking":
                    let enabled = terminalMouseReports(UInt8(v[0]), UInt8(v[1]), Int32(v[2]), v[3] != 0, v[4] != 0)
                    try check(enabled == (v[5] != 0), name)
                default:
                    throw ReplayError("Unknown event \(kind)")
                }
            }
            try check(packet == expected, "\(kind) \(name) \(v): \(packet.count) vs \(expected.count) bytes")
        }
    }

    static func run(_ directory: URL) throws {
        let data = try Data(contentsOf: directory.appendingPathComponent("keyboard-mouse.json"))
        let examples = try JSONDecoder().decode([Example].self, from: data)
        try check(examples.count == 231, "missing input examples")
        for example in examples { try example.verify() }

        var output = [UInt8](repeating: 0, count: 32)
        for mask: UInt16 in 0..<16 {
            var letter: UInt8 = 105
            let count = encodeFixtermsKey(&letter, 1, mask, 105, &output)
            let wire = (mask & 1) + (mask & 4) / 2 + 5
            let expected = mask & 2 == 0 ? "" : "\u{1b}[105;\(wire)u"
            try check(output.prefix(count).elementsEqual(expected.utf8), "fixterms \(mask)")
            for key: UInt32 in 0..<176 {
                for modes: UInt8 in 0..<16 {
                    let size = encodeTerminalFunctionKey(key, mask, modes, &output)
                    try check((0...32).contains(size), "function key \(key) \(mask) \(modes)")
                }
            }
        }

        let commit = Array(String(repeating: "中文é", count: 1024).utf8)
        try commit.withUnsafeBufferPointer { bytes in
            let key = TerminalKeyInput(key: 20, base: 97, action: 1, text: bytes)
            var result = [UInt8]()
            try check(key.withPacket { result = Array($0) } && result == commit, "long IME commit")
            try check(!key.encode { _, _ in false }, "failed key sink")
        }
    }
}
