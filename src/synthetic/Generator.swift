import Foundation

/// Keep seeded corpora stable. The original generator draws a 21-bit
/// integer for a Unicode scalar, a 64-bit integer for a length, and uses
/// the leading zero count to sample the floating-point exponent.
extension CorpusRandom {
    mutating func decimal() -> Double {
        let raw = next()
        var zeros = raw.leadingZeroBitCount
        if zeros >= 12 {
            zeros = 12
            while zeros < 1022 {
                let extra = next().leadingZeroBitCount
                zeros += extra
                if extra != 64 { break }
            }
        }
        return Double(bitPattern: UInt64(max(0, 1022 - zeros)) << 52 | (raw & 0xfffffffffffff))
    }

    mutating func chance(_ rate: Double) -> Bool { rate > 0 && decimal() < rate }
    mutating func coin() -> Bool { next() & 1 == 1 }

    mutating func length(_ range: ClosedRange<Int>) -> Int {
        range.lowerBound + Int(next().multipliedFullWidth(by: UInt64(range.count)).high)
    }

    mutating func scalar(_ low: UInt64, _ high: UInt64) -> UInt32 {
        UInt32(low + (((next() & 0x1fffff) * (high - low + 1)) >> 21))
    }

    mutating func bytes(_ size: Int, from alphabet: [UInt8]) -> [UInt8] {
        var result = [UInt8]()
        result.reserveCapacity(size)
        var word: UInt64 = 0
        for index in 0..<size {
            if index % 8 == 0 { word = next() }
            result.append(alphabet[Int(word & 255) % alphabet.count])
            word >>= 8
        }
        return result
    }
}

@main struct Generator {
    static func main() {
        do {
            signal(SIGPIPE, SIG_IGN)
            let options = try Arguments(Array(CommandLine.arguments.dropFirst()))
            var random = try CorpusRandom(seed: options.number("seed", clock_gettime_nsec_np(CLOCK_REALTIME), minimum: 0))
            let limit = try options.number("records", Int.max)
            let common = ["seed", "records"]
            let generate: (inout CorpusRandom) -> [UInt8]
            switch options.action {
            case "ascii":
                try options.validate(common + ["line-min", "line-max"], data: false)
                let lower = try options.number("line-min", 0, minimum: 0)
                let upper = try max(lower, options.number("line-max", 0, minimum: 0))
                let range = upper == 0 ? 1024...1024 : max(1, lower)...upper
                let alphabet = Array(UInt8(33)...126)
                generate = { random in
                    let count = random.length(range)
                    return random.bytes(count, from: alphabet) + (upper == 0 ? [] : [13, 10])
                }
            case "kitty":
                try options.validate(common + ["data-len"], data: false)
                let size = try options.number("data-len", 4096, minimum: 0)
                let alphabet = Array("+/0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz".utf8)
                generate = { random in
                    let id = random.below(UInt32(1_000_000)) + 1
                    let count = random.length((size - size % 4)...(size - size % 4))
                    return Array("\u{1b}_Ga=t,f=100,i=\(id);".utf8) + random.bytes(count, from: alphabet) + [27, 92]
                }
            case "osc":
                try options.validate(common + ["style", "p-valid"], data: false)
                let parser = try options.value("style", "streaming", allowed: ["streaming", "parser"]) == "parser"
                let rate = try options.decimal("p-valid", 0.5, maximum: 1)
                generate = { $0.osc(parser: parser, rate: rate) }
            case "styled", "utf8":
                let text = try TextCorpus(options, common: common)
                generate = { text.record(&$0) }
            default: throw ReplayError("Expected +ascii, +kitty, +osc, +styled or +utf8")
            }
            let output = FileHandle.standardOutput
            var block = Data()
            for _ in 0..<limit {
                block.append(contentsOf: generate(&random))
                if block.count >= 65536 {
                    try output.write(contentsOf: block)
                    block.removeAll(keepingCapacity: true)
                }
            }
            if !block.isEmpty { try output.write(contentsOf: block) }
        } catch {
            let failure = error as NSError
            let cause = failure.userInfo[NSUnderlyingErrorKey] as? NSError ?? failure
            if cause.domain == NSPOSIXErrorDomain && cause.code == EPIPE { return }
            FileHandle.standardError.write(Data("generator failed: \(error)\n".utf8))
            exit(1)
        }
    }
}
