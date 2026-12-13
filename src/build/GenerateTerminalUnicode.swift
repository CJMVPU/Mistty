// Generate the packed terminal properties and font presentation ranges from
// the pinned Unicode Character Database. The output contains data only.
import Foundation

private enum Break: Int, CaseIterable {
    // Numeric order is shared with the standalone interpreter.
    case other, prepend, regional, spacing, leading, vowel, trailing, lv, lvt
    case zwj, zwnj, pictograph, modifierBase, modifier, extend, extendingLinker, linker, consonant

    var indicExtend: Bool { self == .extend || self == .zwj }
    var extends: Bool { self == .extend || self == .extendingLinker || self == .zwnj }
    var picture: Bool { self == .pictograph || self == .modifierBase }
    var emojiPart: Bool { picture || extends || self == .zwj || self == .modifier }

    // Low input bit tracks a preceding Indic linker. The upper pair tracks
    // an extended pictograph or the parity of consecutive regional indicators.
    func transition(to next: Break, state: Int) -> UInt8 {
        let linker = self == .linker || self == .extendingLinker || (state & 1 != 0 && indicExtend)
        let carry = linker && next.indicExtend ? 1 : 0
        let inPicture = state & 2 != 0 && emojiPart && next.emojiPart
        let prior = inPicture ? 2 : 0
        let hangul = (self == .leading && [.leading, .vowel, .lv, .lvt].contains(next)) ||
            ((self == .lv || self == .vowel) && (next == .vowel || next == .trailing)) ||
            ((self == .lvt || self == .trailing) && next == .trailing)
        let result: Int
        if hangul || next == .spacing || self == .prepend {
            result = prior << 1
        } else if linker && next == .consonant {
            result = 0
        } else if picture && (next.extends || next == .zwj || (self == .modifierBase && next == .modifier)) {
            result = 4
        } else if inPicture && picture {
            // A boundary before a new pictograph can retain picture context.
            result = 5
        } else if inPicture && (extends || self == .modifier) && (next.extends || next == .zwj) {
            result = 4
        } else if inPicture && self == .zwj && next.picture {
            result = 0
        } else if self == .regional && next == .regional {
            result = state == 4 ? 1 : 8
        } else {
            result = next.extends || next == .zwj ? 0 : 1
        }
        return UInt8(result | (carry << 1))
    }
}

private struct Scalar {
    var kind = Break.other
    var symbol = false
    var wide = false
    var invisible = false
    var mark = false
    var variation = false
    var presentation = false

    func bits(_ code: Int) -> UInt16 {
        let hidden = invisible && code != 0xad
        let zero = hidden || mark || [.modifier, .vowel, .trailing, .prepend].contains(kind)
        let double = wide || kind == .regional || code == 0x2e3a || code == 0x2e3b
        let width = hidden || (zero && kind != .modifier && kind != .prepend) ? 0 : (double ? 2 : 1)
        let flags = (zero ? 4 : 0) | (variation ? 256 : 0) | (kind == .pictograph ? 512 : 0)
        return UInt16(width | flags | (kind.rawValue << 3))
    }
}

private struct Database {
    let root: URL
    var scalars = Array(repeating: Scalar(), count: 0x110000)

    mutating func read(_ path: String, update: (inout Scalar, Int, [String]) -> Void) throws {
        let contents = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        for line in contents.split(whereSeparator: \.isNewline) {
            // DerivedEastAsianWidth supplies defaults for unassigned ideographs.
            let missing = path.hasSuffix("EastAsianWidth.txt") && line.hasPrefix("# @missing:")
            let body = missing ? line.dropFirst("# @missing:".count) : line.prefix { $0 != "#" }
            let fields = body.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            guard fields.count >= 2 else { continue }
            let interval = fields[0].prefix { $0 != " " }.split(separator: ".")
            guard let start = interval.first.flatMap({ Int($0, radix: 16) }),
                  let end = interval.last.flatMap({ Int($0, radix: 16) }),
                  start <= end, end < scalars.count else { fatalError("Invalid Unicode range in \(path) \(line)") }
            for code in start...end { update(&scalars[code], code, fields) }
        }
    }

    mutating func load() throws {
        try read("extracted/DerivedGeneralCategory.txt") { value, _, fields in
            value.mark = fields[1] == "Mn" || fields[1] == "Me"
            value.invisible = ["Cc", "Cs", "Zl", "Zp"].contains(fields[1])
        }
        try read("extracted/DerivedEastAsianWidth.txt") { value, _, fields in
            value.wide = fields[1] == "W" || fields[1] == "F" || fields[1] == "Wide"
        }
        let classes: [String: Break] = [
            "Prepend": .prepend, "Regional_Indicator": .regional, "SpacingMark": .spacing,
            "L": .leading, "V": .vowel, "T": .trailing, "LV": .lv, "LVT": .lvt,
            "ZWJ": .zwj, "Extend": .extend, "CR": .other, "LF": .other, "Control": .other
        ]
        try read("auxiliary/GraphemeBreakProperty.txt") { value, code, fields in
            guard let kind = classes[fields[1]] else { fatalError("Unknown grapheme class \(fields[1])") }
            value.kind = code == 0x200c ? .zwnj : kind
        }
        try read("DerivedCoreProperties.txt") { value, _, fields in
            if fields[1] == "Default_Ignorable_Code_Point" { value.invisible = true }
            if fields[1] == "InCB" {
                switch fields[2] {
                case "Consonant": value.kind = .consonant
                case "Linker": value.kind = value.kind == .extend ? .extendingLinker : .linker
                case "Extend": break
                default: fatalError("Unknown conjunct class \(fields[2])")
                }
            }
        }
        try read("emoji/emoji-data.txt") { value, _, fields in
            switch fields[1] {
            case "Emoji_Presentation": value.presentation = true
            case "Emoji_Modifier": value.kind = .modifier
            case "Emoji_Modifier_Base": value.kind = .modifierBase
            case "Extended_Pictographic" where value.kind == .other: value.kind = .pictograph
            default: break
            }
        }
        try read("emoji/emoji-variation-sequences.txt") { value, _, fields in
            if fields[0].hasSuffix("FE0E") { value.variation = true }
        }
    }

    func emit(binary: String) throws {
        var blocks = [UInt16]()
        var properties = [UInt16]()
        var blockOffsets = [[UInt16]: UInt16]()
        for start in stride(from: 0, to: 1 << 21, by: 256) {
            let block: [UInt16] = (start..<(start + 256)).map { $0 < scalars.count ? scalars[$0].bits($0) : 5 }
            if let offset = blockOffsets[block] {
                blocks.append(offset)
            } else {
                let offset = UInt16(properties.count)
                blocks.append(offset)
                blockOffsets[block] = offset
                properties.append(contentsOf: block)
            }
        }
        var boundaries = [UInt8](repeating: 1, count: 8192)
        for left in Break.allCases {
            for right in Break.allCases {
                for state in 0...4 {
                    let key = (right.rawValue << 8) | (left.rawValue << 3) | state
                    boundaries[key] = left.transition(to: right, state: state)
                }
            }
        }
        // The same UCD revision supplies terminal width, grapheme state,
        // emoji presentation and full, locale-independent key identity.
        var emoji: [UInt32] = []
        var i = 0
        while i < scalars.count {
            guard scalars[i].presentation else { i += 1; continue }
            emoji.append(UInt32(i))
            while i < scalars.count && scalars[i].presentation { i += 1 }
            emoji.append(UInt32(i - 1))
        }
        var folds: [UInt64] = []
        var source = self
        try source.read("CaseFolding.txt") { _, code, fields in
            guard code >= 128, fields[1] == "C" || fields[1] == "F" else { return }
            let parts = fields[2].split(separator: " ")
            precondition((1...3).contains(parts.count))
            var mapped: UInt64 = 0
            for (position, value) in parts.enumerated() {
                mapped |= UInt64(value, radix: 16)! << (position * 21)
            }
            folds.append(UInt64(code))
            folds.append(mapped)
        }
        // The five contiguous arrays start after six byte offsets.
        var data = Data(count: 24)
        var offsets: [UInt32] = []
        func append<T>(_ values: [T]) {
            offsets.append(UInt32(data.count))
            values.withUnsafeBytes { data.append(contentsOf: $0) }
        }
        append(blocks)
        append(properties)
        append(boundaries)
        append(emoji)
        append(folds)
        offsets.append(UInt32(data.count))
        offsets.withUnsafeBytes { data.replaceSubrange(0..<24, with: $0) }
        try data.write(to: URL(fileURLWithPath: binary))
    }
}

guard (3...4).contains(CommandLine.arguments.count) else { fatalError("Expected UCD directory, binary output and optional Swift output") }
private var database = Database(root: URL(fileURLWithPath: CommandLine.arguments[1]))
try database.load()
try database.emit(binary: CommandLine.arguments[2])

// Benchmark-only reference index derived independently of renderer switches.
if CommandLine.arguments.count == 4 {
    let blocks: Set<String> = ["Arrows", "Dingbats", "Emoticons", "Miscellaneous Symbols",
                               "Enclosed Alphanumerics", "Enclosed Alphanumeric Supplement",
                               "Miscellaneous Symbols and Pictographs", "Transport and Map Symbols"]
    try database.read("Blocks.txt") { scalar, _, fields in scalar.symbol = blocks.contains(fields[1]) }
    try database.read("extracted/DerivedGeneralCategory.txt") { scalar, _, fields in
        if fields[1] == "Co" { scalar.symbol = true }
    }
    var ranges: [String] = []
    var start: Int?
    for index in 0...database.scalars.count {
        if index < database.scalars.count && database.scalars[index].symbol {
            if start == nil { start = index }
        } else if let first = start {
            ranges.append("\(first)...\(index - 1)")
            start = nil
        }
    }
    let source = "let referenceSymbols: [ClosedRange<Int>] = [" + ranges.joined(separator: ", ") + "]\n"
    try source.write(toFile: CommandLine.arguments[3], atomically: true, encoding: .utf8)
}
