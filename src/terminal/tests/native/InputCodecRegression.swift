import Foundation

enum InputCodecRegression {
    // String(decoding:) implements maximal-subpart replacement. At a read
    // boundary only, defer the last scalar if it can still be completed.
    // At ESC the prefix is final and any incomplete scalar must be replaced.
    private static func boundary(_ bytes: [UInt8]) -> Int {
        if let escape = bytes.firstIndex(of: 27) { return escape }
        for start in bytes.indices.suffix(3).reversed() {
            let first = bytes[start]
            if first < 0x80 { break }
            if first < 0xc0 { continue }
            let length = first < 0xe0 ? 2 : first < 0xf0 ? 3 : 4
            let missing = length - (bytes.count - start)
            if missing > 0 {
                for fill: UInt8 in [0x80, 0xbf] {
                    let candidate = Array(bytes[start...]) + Array(repeating: fill, count: missing)
                    if String(validating: candidate, as: UTF8.self) != nil { return start }
                }
            }
            break
        }
        return bytes.count
    }

    private static func compare(_ bytes: [UInt8]) throws {
        let end = boundary(bytes)
        let scalars = String(decoding: bytes[..<end], as: UTF8.self).unicodeScalars.map(\.value)
        var written = 0
        var output = Array(repeating: UInt32.max, count: bytes.count + 1)
        let consumed = bytes.withUnsafeBufferPointer { decodeTerminalUTF8($0.baseAddress!, $0.count, &output, &written) }
        try check(consumed == end && written == scalars.count && output.prefix(written).elementsEqual(scalars)
                  && output.last == .max, "Bulk UTF-8 mismatch for \(bytes)")
        var state: UInt32 = 0
        var incremental: [UInt32] = []
        for byte in bytes {
            var value = stepTerminalUTF8(&state, byte)
            if value == .max { continue }
            if value >> 31 != 0 {
                incremental.append(value & 0x1f_ffff)
                value = stepTerminalUTF8(&state, byte)
                if value == .max { continue }
            }
            if byte == 27 { break }
            incremental.append(value)
        }
        try check(incremental == scalars && (state == 0) == (end == bytes.count || bytes[end] == 27),
                  "Incremental UTF-8 mismatch for \(bytes)")
        var index = 0
        while index < written {
            let run = output.withUnsafeBufferPointer { terminalTextRun($0.baseAddress!, from: index, count: written) }
            let next = Int(run & 0x7fff)
            func control(_ code: UInt32) -> Bool { code < 32 || (128...159).contains(code) }
            let flag = run & 0x8000 != 0
            try check(next > index && next <= written && scalars[index..<next].allSatisfy { control($0) == flag }
                      && (next == written || control(scalars[next]) != flag), "UTF-8 text run at \(index) for \(bytes)")
            index = next
        }
    }

    static func utf8() throws {
        for text in ["Hello, World!", "😄✤ÁA", String(repeating: "hello", count: 128),
                     String(repeating: "hello", count: 64) + "\u{1b}" + String(repeating: "world", count: 64),
                     "\u{1b}[?5s", "终端👩🏽‍💻\r\n\u{85}A"] {
            try compare(Array(text.utf8))
        }
        let cases: [[UInt8]] = [
            [0xc2], [0xe0, 0], [0xf0, 0x90], [0xc2, 1], [0xff], [0xe2, 0x28], [0xf0, 0x90, 0x28],
            [0x80, 0x80, 98], [0xc0, 0xc0, 98], [0x80, 98], [0xc0, 0xaf, 98], [0xed, 0xa0, 0x80, 98],
            [0x80, 0xc3, 0xa9, 0x80], [0xc2, 27, 91, 48, 109], [0xe0, 0xa0, 27, 88], [0x80, 27],
            // Unicode Standard tables 3-8 through 3-11.
            [0xc0, 0xaf, 0xe0, 0x80, 0xbf, 0xf0, 0x81, 0x82, 0x41],
            [0xed, 0xa0, 0x80, 0xed, 0xbf, 0xbf, 0xed, 0xaf, 0x41],
            [0xf4, 0x91, 0x92, 0x93, 0xff, 0x41, 0x80, 0xbf, 0x42],
            [0xe1, 0x80, 0xe2, 0xf0, 0x91, 0x92, 0xf1, 0xbf, 0x41],
        ]
        for bytes in cases {
            for prefix in [0, 1, 2, 5, 15, 16, 31, 32] {
                for count in 0...bytes.count {
                    try compare(Array(repeating: 65, count: prefix) + bytes.prefix(count))
                }
            }
        }
        var rng = CorpusRandom(seed: 0xf00dface)
        for _ in 0..<10_000 {
            let length = rng.below(UInt(258))
            let style = rng.below(UInt8(3))
            var bytes: [UInt8] = []
            for _ in 0..<length {
                let byte: UInt8
                switch style {
                case 0:
                    switch rng.below(UInt8(21)) {
                    case 0: byte = 27
                    case 1: byte = rng.below(UInt8(32))
                    case 2: byte = UInt8(truncatingIfNeeded: rng.next())
                    default: byte = 32 + rng.below(UInt8(95))
                    }
                case 1:
                    switch rng.below(UInt8(4)) {
                    case 0: byte = 128 + rng.below(UInt8(64))
                    case 1: byte = 192 + rng.below(UInt8(64))
                    case 2: byte = 27
                    default: byte = 32 + rng.below(UInt8(95))
                    }
                default: byte = UInt8(truncatingIfNeeded: rng.next())
                }
                bytes.append(byte)
            }
            try compare(bytes)
        }
    }

    static func base64() throws {
        var carry: UInt32 = 0
        func decode(_ text: String, _ policy: TerminalBase64.Policy, capacity: Int = 128) -> Data? {
            var result = [UInt8](repeating: 0, count: capacity)
            let length = Array(text.utf8).withUnsafeBufferPointer { input in
                result.withUnsafeMutableBufferPointer {
                    TerminalBase64.decode(input, into: $0, policy: policy, carry: &carry)
                }
            }
            return length.map { Data(result.prefix($0)) }
        }
        for text in ["", "aGVsbG8gd29ybGQ=", "bGlnaHQgdw==", "Zm9vYmFy",
                     "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/",
                     "c29tZSBsb25nZXIgZGF0YSB3aXRoIHBhZGRpbmc+Pz8="] {
            let expected = Data(base64Encoded: text)!
            for policy: TerminalBase64.Policy in [.clipboard, .selection, .image] {
                try check(decode(text, policy, capacity: expected.count) == expected, "\(policy) \(text)")
                if !expected.isEmpty {
                    try check(decode(text, policy, capacity: expected.count - 1) == nil, "\(policy) short output")
                }
            }
            for size in 1...max(text.count, 1) {
                var actual = Data()
                for offset in stride(from: 0, to: text.count, by: size) {
                    let chunk = String(text.dropFirst(offset).prefix(size))
                    guard let bytes = decode(chunk, .chunk) else { throw ReplayError("Invalid chunk \(chunk)") }
                    actual.append(bytes)
                }
                try check(carry == 0 && actual == expected, "Base64 chunk size \(size) for \(text)")
            }
        }
        for invalid in ["bGlnaHQgdw=", "bGln!!Qgdw==", "bGlnaHQgdw==\n", "\nbGlnaHQgdw==", "bGlnaHQg dw==",
                        "!!!!", "=", "==", "A===", "AB=C", "Zm9v YmFy", "bGlna"] {
            try check(decode(invalid, .clipboard) == nil && decode(invalid, .selection) == nil, invalid)
        }
        for (text, plain) in [("bGlnaHQgdw", "light w"), ("bGl", "li")] {
            try check(decode(text, .clipboard) == nil && decode(text, .selection) == Data(plain.utf8), text)
        }
        try check(decode(" Zm9v\tYmFy\r\n", .image) == Data("foobar".utf8), "image whitespace")
        for invalid in ["!!!!", "SGVs!!!bG8=", "\nc29tZSBkYXRh", "Z29vZA==SGVsbG8=", "YQ=X", "=AAA"] {
            try check(decode(invalid, .chunk) == nil, invalid)
        }
        try check(decode("Z29vZA=", .chunk) == Data("goo".utf8) && carry != 0, "split padding")
        try check(decode("=SGVs", .chunk) == nil, "trailing data after padding")
        carry = 0
        for (part, plain) in [("Z29vZA==", "good"), ("SGVsbG8=", "Hello"), ("Z29vZA=", "goo"),
                              ("=", "d"), ("bW9yZQ==", "more"), ("SGVsbG8", "Hel"), ("=", "lo")] {
            try check(decode(part, .chunk) == Data(plain.utf8), part)
        }
        try check(carry == 0, "incomplete Base64 quantum")
    }
}
