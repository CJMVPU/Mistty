import Foundation

/// Exercise the production raw-block codec with an independent LZ4 walker.
/// GHOSTTY_LZ4_SLOW extends the input sweep and mutation budget.
final class HistoryCodecRegression {
    private let workspace = UnsafeMutableRawPointer.allocate(byteCount: historyLZ4WorkspaceSize(), alignment: 16)
    private var random = CorpusRandom(seed: 0x4c5a3403)
    private var blocks = 0
    private var probes = 0
    private static let boundaries = [
        0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 31, 32, 33, 63, 64, 65,
        254, 255, 256, 269, 270, 271, 272, 1023, 1024, 4095, 4096, 4097
    ]
    private enum Shape: CaseIterable { case random, runs, periodic, cells, words, sparse, mixed }

    deinit { workspace.deallocate() }

    private func below(_ limit: Int) -> Int { Int(random.below(UInt64(limit))) }
    private func byte() -> UInt8 { UInt8(truncatingIfNeeded: random.next()) }

    private func input(_ shape: Shape, _ count: Int, period: Int? = nil) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        let distance = period ?? below(40) + 1
        let words = Array("terminal command shell name prompt directory cursor ".utf8)
        var i = 0
        while i < count {
            let mode = shape == .mixed ? Shape.allCases[below(6)] : shape
            switch mode {
            case .random: bytes[i] = byte()
            case .periodic: bytes[i] = i < distance ? byte() : bytes[i - distance]
            case .runs:
                let end = min(count, i + 1 + below(300))
                let value = byte()
                while i < end { bytes[i] = value; i += 1 }
                continue
            case .cells:
                if i + 8 <= count {
                    if i >= 8 && below(2) == 0 {
                        let back = (1 + below(min(i / 8, 256))) * 8
                        for j in 0..<8 { bytes[i + j] = bytes[i + j - back] }
                    } else {
                        bytes[i] = 32 + random.below(UInt8(95))
                        bytes[i + 1] = byte() & 3
                    }
                    i += 8
                    continue
                }
                bytes[i] = byte()
            case .words:
                let start = below(words.count)
                let length = min(1 + below(24), count - i)
                for j in 0..<length { bytes[i + j] = words[(start + j) % words.count] }
                i += length
                continue
            case .sparse: if below(100) < 4 { bytes[i] = byte() }
            case .mixed: preconditionFailure()
            }
            i += 1
        }
        return bytes
    }

    private func walk(_ encoded: [UInt8], source: [UInt8]) throws {
        var cursor = 0, written = 0
        func read() throws -> Int {
            guard cursor < encoded.count else { throw ReplayError("truncated sequence") }
            defer { cursor += 1 }
            return Int(encoded[cursor])
        }
        func length(_ initial: Int) throws -> Int {
            guard initial == 15 else { return initial }
            var result = 15
            while true {
                let extra = try read()
                result += extra
                if extra < 255 { return result }
            }
        }
        while true {
            let token = try read()
            let literals = try length(token >> 4)
            try check(literals <= encoded.count - cursor && literals <= source.count - written, "literal overrun")
            try check(encoded[cursor..<(cursor + literals)].elementsEqual(source[written..<(written + literals)]), "literal mismatch")
            cursor += literals
            written += literals
            if cursor == encoded.count {
                try check(written == source.count && (literals == written || literals >= 5), "invalid final literal sequence")
                return
            }
            let offset = try read() + 256 * read()
            let count = try length(token & 15) + 4
            try check(offset > 0 && offset <= written && source.count - written >= 12 &&
                      count <= source.count - written - 5, "invalid match")
            let origin = written - offset
            try check(source[origin..<(origin + count)].elementsEqual(source[written..<(written + count)]), "wrong back-reference")
            written += count
        }
    }

    private func encode(_ input: [UInt8], capacity: Int) -> [UInt8] {
        var result = [UInt8](repeating: 0, count: max(1, capacity))
        let size = input.withUnsafeBytes { bytes in
            result.withUnsafeMutableBytes { output in
                encodeHistoryLZ4(bytes.baseAddress!, input.count, output.baseAddress!, capacity, workspace)
            }
        }
        result.removeLast(result.count - size)
        return result
    }

    private func verify(_ input: [UInt8], mutations: Int = 0, prefixes: Bool = false) throws {
        blocks += 1
        let bound = input.count + input.count / 255 + 16
        let encoded = encode(input, capacity: bound)
        try check(!encoded.isEmpty && encoded.count <= bound, "compression bound")
        try walk(encoded, source: input)
        let output = UnsafeMutableRawPointer.allocate(byteCount: input.count + 17, alignment: 16)
        defer { output.deallocate() }
        func decode(_ bytes: [UInt8], size: Int, prefix: Int? = nil) throws -> UInt8 {
            probes += 1
            memset(output + size, 0xa7, 16)
            let status = bytes.withUnsafeBytes { decodeHistoryLZ4($0.baseAddress, prefix ?? bytes.count, output, size) }
            try check((output + size).loadUnaligned(as: SIMD16<UInt8>.self) == .init(repeating: 0xa7), "output overrun")
            return status
        }
        let status = try decode(encoded, size: input.count)
        try check(status == 0 && UnsafeRawBufferPointer(start: output, count: input.count).elementsEqual(input), "roundtrip")
        if !input.isEmpty {
            let short = try decode(encoded, size: input.count - 1)
            try check(short == 3, "undersized destination")
        }
        let large = try decode(encoded, size: input.count + 1)
        try check(large == 4, "oversized destination")
        for _ in 0..<mutations {
            var damaged = encoded
            for _ in 0...below(4) { damaged[below(damaged.count)] ^= 1 << below(8) }
            _ = try decode(damaged, size: input.count)
            _ = try decode(damaged, size: below(input.count + 1), prefix: below(damaged.count + 1))
        }
        if prefixes {
            for end in encoded.indices { _ = try decode(encoded, size: input.count, prefix: end) }
        }
    }

    private func compatibility() throws {
        let literal = Array("0123456789abcde".utf8)
        try check(encode(literal, capacity: 17) == [240, 0] + literal && encode(literal, capacity: 16).isEmpty, "exact bound")
        try check(encode([], capacity: 1) == [0] && encode([], capacity: 0).isEmpty, "empty literal")
        let invalid: [([UInt8], Int, UInt8)] = [
            ([240], 32, 1), ([16, 97, 1], 5, 1), ([16, 97, 0, 0], 5, 2), ([16, 97, 2, 0], 5, 2),
            ([16, 97, 1, 0], 4, 3), ([0], 1, 4), ([31, 97, 1, 0, 255], 32, 1)
        ]
        for (input, count, expected) in invalid {
            var output = [UInt8](repeating: 0, count: count)
            let result = input.withUnsafeBytes { decodeHistoryLZ4($0.baseAddress, input.count, &output, count) }
            try check(result == expected, "error status \(input)")
        }
        for period in Array(1...33) + [63, 127, 255, 256, 65535] {
            let seed = input(.random, period)
            for extra in [0, 1, 15, 253, 255, 256, 510] {
                var block = [UInt8(min(period, 15) << 4 | 15)]
                func extend(_ length: Int) {
                    block += repeatElement(255, count: length / 255)
                    block.append(UInt8(length % 255))
                }
                if period >= 15 { extend(period - 15) }
                block += seed
                block += [UInt8(period & 255), UInt8(period >> 8)]
                extend(extra)
                block += [80, 1, 2, 3, 4, 5]
                let expected = seed + (0..<(19 + extra)).map { seed[$0 % period] } + [1, 2, 3, 4, 5]
                var output = [UInt8](repeating: 0, count: expected.count)
                let code = block.withUnsafeBytes { decodeHistoryLZ4($0.baseAddress, block.count, &output, expected.count) }
                try check(code == 0 && expected == output, "match period \(period), extension \(extra)")
            }
        }
    }

    func run() throws {
        try compatibility()
        let slow = getenv("GHOSTTY_LZ4_SLOW") != nil
        for shape in Shape.allCases {
            for length in Self.boundaries + Array(0...(slow ? 2048 : 96)) { try verify(input(shape, length)) }
            try verify(input(shape, 400 * 1024))
        }
        let rounds = slow ? 512 : 24
        let mutations = slow ? 4096 : 64
        for _ in 0..<rounds {
            let scale = below(1024)
            let length = (scale * scale * (slow ? 512 : 32)) / 1024
            let block = input(Shape.allCases[below(Shape.allCases.count)], length)
            try verify(block, mutations: mutations / rounds + 1)
        }
        let periods = [1, 2, 3, 4, 8, 9, 17, 65534, 65535, 65536, 65537]
        let extended = Array(1...33) + [48, 63, 64, 65, 127, 128, 255, 256, 257, 4095, 4096, 32768, 65533, 65538]
        for distance in Set(slow ? periods + extended : periods).sorted() {
            try verify(input(.periodic, (slow ? 320 : 160) * 1024, period: distance))
        }
        try verify(input(.words, 16384), mutations: mutations, prefixes: true)
        print("LZ4 checked \(blocks) blocks and \(probes) decodes, exhaustive=\(slow)")
    }
}
