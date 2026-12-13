struct TextCorpus {
    private let weights: [Double]
    private let styled, printable: Bool
    private let lines, runs: ClosedRange<Int>
    private let invalid, style, grapheme, link: Double

    init(_ args: Arguments, common: [String]) throws {
        let styled = args.action == "styled"
        self.styled = styled
        let keys = ["weight-one", "weight-two", "weight-three", "weight-four"]
        let options = styled ? ["style-rate", "grapheme-rate", "osc8-rate", "line-min", "line-max", "run-min", "run-max"] :
            ["ascii-printable-only", "invalid-rate"]
        try args.validate(common + keys + options, data: false)
        var sum = 0.0
        weights = try keys.map { key in
            sum += try args.decimal(key, styled && key != "weight-one" ? 0 : 1)
            return sum
        }
        guard sum > 0 && sum.isFinite else { throw ReplayError("Expected a positive finite weight sum") }
        printable = try args.flag("ascii-printable-only")
        invalid = try args.decimal("invalid-rate", 0, maximum: 1)
        style = try args.decimal("style-rate", 0, maximum: 1)
        grapheme = try args.decimal("grapheme-rate", 0, maximum: 1)
        link = try args.decimal("osc8-rate", 0, maximum: 1)
        let line = try args.number("line-min", 40)
        let run = try args.number("run-min", 4)
        lines = try line...max(line, args.number("line-max", 80))
        runs = try run...max(run, args.number("run-max", 16))
    }

    private func width(_ random: inout CorpusRandom) -> Int {
        let point = random.decimal() * weights[3]
        return 1 + (weights.firstIndex { $0 > point } ?? 3)
    }

    private static let malformed: [[UInt8]] = [
        [0x80], [0xc0], [0xff], [0xc2, 0x20], [0xc0, 0xaf], [0x80, 0x80],
        [0xed, 0xa0, 0x80], [0xe2, 0x28, 0x7a], [0xf0, 0x90, 0x28, 0x7a]
    ]

    func record(_ random: inout CorpusRandom) -> [UInt8] {
        if styled { return line(&random) }
        let length = Int(min(1024, max(1, random.next())))
        var result = [UInt8]()
        result.reserveCapacity(length)
        while result.count < length {
            let remaining = length - result.count
            if random.chance(invalid) {
                let count = [3, 6, 8, 9][min(remaining, 4) - 1]
                result += Self.malformed[Int(random.below(UInt64(count)))]
                continue
            }
            while true {
                let value = switch min(remaining, width(&random)) {
                case 1: printable ? random.scalar(0x20, 0x7e) : random.scalar(0, 127)
                case 2: random.scalar(0x80, 0x7ff)
                case 3: random.scalar(0x800, 0xffff)
                default: random.scalar(0x10000, 0x10ffff)
                }
                guard let scalar = Unicode.Scalar(value) else { continue }
                result += scalar.utf8
                break
            }
        }
        return result
    }

    private func line(_ random: inout CorpusRandom) -> [UInt8] {
        let end = "\u{1b}]8;;\u{1b}\\"
        var open = false, active = false
        var bytes = [UInt8]()
        var remaining = random.length(lines)
        while remaining > 0 {
            if random.chance(style) {
                let code = sgr(&random)
                active = code != "0"
                bytes += "\u{1b}[\(code)m".utf8
            }
            if random.chance(link) {
                bytes += (open ? end : "\u{1b}]8;;http://example.com/\(random.below(UInt16(1024)))\u{1b}\\").utf8
                open.toggle()
            }
            let count = min(remaining, random.length(runs))
            for _ in 0..<count {
                let value: UInt32 = switch width(&random) {
                case 1: random.chance(0.15) ? 32 : random.scalar(0x21, 0x7e)
                case 2: random.scalar(0xc0, 0x24f)
                case 3: random.coin() ? random.scalar(0x3041, 0x30fe) : random.scalar(0x4e00, 0x9fff)
                default: random.scalar(0x1f600, 0x1f64f)
                }
                bytes += Unicode.Scalar(value)!.utf8
                if random.chance(grapheme) { bytes += Unicode.Scalar(random.scalar(0x300, 0x36f))!.utf8 }
            }
            remaining -= count
        }
        if active { bytes += "\u{1b}[0m".utf8 }
        if open { bytes += end.utf8 }
        return bytes + [13, 10]
    }

    private func sgr(_ random: inout CorpusRandom) -> String {
        let kind = random.below(UInt8(8))
        switch kind {
        case 0: return "0"
        case 1: return String((random.coin() ? 30 : 90) + random.below(UInt8(8)))
        case 2: return String((random.coin() ? 40 : 100) + random.below(UInt8(8)))
        case 3, 4: return "\(kind == 3 ? 38 : 48);5;\(random.next() & 255)"
        case 5, 6:
            let rgb = (0..<3).map { _ in String(random.below(UInt8(6)) * 51) }
            return "\(kind == 5 ? 38 : 48);2;" + rgb.joined(separator: ";")
        default: return ["1", "3", "4", "7", "9"][Int(random.below(UInt64(5)))]
        }
    }
}
