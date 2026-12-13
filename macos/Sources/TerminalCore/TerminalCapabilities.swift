/// XTGETTCAP uses hexadecimal keys and returns one DCS for each known
/// capability. Build the lookup once from the same entry installed by tic.
nonisolated struct TerminalCapabilities {
    private var replies: [[UInt8]: [UInt8]] = [:]
    private var longestKey = 0

    init(terminfo: String) {
        let source = Array(terminfo.utf8)
        var index = 0
        while index < source.count {
            switch source[index] {
            case 9, 10, 13, 32: index += 1
            case 35: index = source[index...].firstIndex(of: 10) ?? source.endIndex
            default:
                let start = index
                while index < source.count && source[index] != 44 {
                    index += source[index] == 92 ? 2 : 1
                }
                guard index < source.count else { return }
                let field = source[start..<index]
                index += 1
                if replies.isEmpty {
                    add("TN", value: Array(field.prefix { $0 != 124 }))
                    add("RGB", value: [56])
                    continue
                }
                let split = field.firstIndex { $0 == 61 || $0 == 35 } ?? field.endIndex
                guard let key = String(validating: field[..<split], as: UTF8.self) else { continue }
                if split == field.endIndex {
                    if !key.hasSuffix("@") { add(key, value: []) }
                } else if field[split] == 61 {
                    add(key, value: Self.string(field[(split + 1)...]))
                } else {
                    guard let text = String(validating: field[(split + 1)...], as: UTF8.self) else { continue }
                    let hex = text.hasPrefix("0x")
                    guard let number = UInt32(text.dropFirst(hex ? 2 : 0), radix: hex ? 16 : 10) else { continue }
                    let value = Array(String(number).utf8)
                    add(key, value: value)
                    if key == "colors" { add("Co", value: value) }
                }
            }
        }
    }

    /// Keep parameterized strings in terminfo notation. Simple key sequences
    /// report ESC and caret controls as the actual control bytes.
    private static func string(_ input: ArraySlice<UInt8>) -> [UInt8] {
        if input.contains(37) { return Array(input) }
        var result: [UInt8] = []
        var remaining = input
        while let byte = remaining.popFirst() {
            if byte == 92 && remaining.first == 69 {
                result.append(27)
                remaining.removeFirst()
            } else if byte == 94, let control = remaining.popFirst() {
                result.append(control == 63 ? 127 : control & 31)
            } else { result.append(byte) }
        }
        return result
    }

    private static func hex(_ bytes: some Collection<UInt8>) -> [UInt8] {
        let digits = Array("0123456789ABCDEF".utf8)
        var result: [UInt8] = []
        result.reserveCapacity(bytes.count * 2)
        for byte in bytes {
            result.append(digits[Int(byte >> 4)])
            result.append(digits[Int(byte & 15)])
        }
        return result
    }

    private mutating func add(_ key: String, value: [UInt8]) {
        let name = Self.hex(key.utf8)
        var reply = Array("\u{1b}P1+r".utf8) + name
        if !value.isEmpty {
            reply.append(61)
            reply += Self.hex(value)
        }
        reply += [27, 92]
        longestKey = max(longestKey, name.count)
        replies[name] = reply
    }

    func respond(to keys: UnsafeBufferPointer<UInt8>, send: ([UInt8]) -> Void) {
        var start = 0
        while start < keys.count {
            let end = keys[start...].firstIndex(of: 59) ?? keys.count
            if end > start, end - start <= longestKey, let reply = replies[Array(keys[start..<end])] {
                send(reply)
            }
            start = end + 1
        }
    }
}
