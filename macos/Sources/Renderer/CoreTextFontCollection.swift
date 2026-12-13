import CoreText
import Foundation

/// The rasterizer and collection must agree on the presentation of a loaded glyph.
/// sbix fonts use color throughout; an OpenType SVG font can mix text and color.
nonisolated final class CoreTextGlyphColors {
    let bitmap: Bool
    private let ranges: [ClosedRange<UInt16>]

    init?(_ font: CTFont) {
        bitmap = CTFontCopyTable(font, UInt32(kCTFontTableSbix), []).map { CFDataGetLength($0) > 0 } ?? false
        guard let table = CTFontCopyTable(font, UInt32(kCTFontTableSVG), []) else {
            ranges = []
            return
        }
        guard let ranges = Self.svgRanges(table) else { return nil }
        self.ranges = ranges
    }

    static func svgRanges(_ table: CFData) -> [ClosedRange<UInt16>]? {
        let size = CFDataGetLength(table)
        guard size >= 6, let bytes = CFDataGetBytePtr(table) else { return nil }
        func word(_ offset: Int) -> UInt16 {
            UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1])
        }
        guard word(0) == 0 else { return nil }
        let list = Int(word(2)) << 16 | Int(word(4))
        guard list <= size - 2 else { return nil }
        let count = Int(word(list))
        let first = list + 2
        guard count <= (size - first) / 12 else { return nil }
        var result: [ClosedRange<UInt16>] = []
        result.reserveCapacity(count)
        for index in 0..<count {
            let offset = first + index * 12
            let start = word(offset), end = word(offset + 2)
            guard start <= end, result.last.map({ $0.upperBound < start }) ?? true else { return nil }
            result.append(start...end)
        }
        return result
    }

    func contains(_ glyph: CGGlyph) -> Bool {
        if bitmap { return true }
        var lower = 0, upper = ranges.count
        while lower < upper {
            let mid = lower + (upper - lower) / 2
            let range = ranges[mid]
            if glyph < range.lowerBound {
                upper = mid
            } else if glyph > range.upperBound {
                lower = mid + 1
            } else {
                return true
            }
        }
        return false
    }
}

/// All mutation is serialized by the shared font grid. Aliases share their face
/// and raster payload, including when a deferred face loads or its size changes.
nonisolated final class CoreTextFontCollection {
    typealias Release = @convention(c) (UnsafeMutableRawPointer) -> Void

    enum Presentation: UInt8 {
        case any, text, emoji, defaultText, defaultEmoji

        func requiresColor(fallback: Bool) -> Bool? {
            switch self {
            case .any: nil
            case .text: false
            case .emoji: true
            case .defaultText: fallback ? false : nil
            case .defaultEmoji: fallback ? true : nil
            }
        }
    }

    nonisolated final class Face {
        var raster: CoreTextRasterFace.Loaded?
        let fallback: Bool
        private(set) var font: CTFont
        private var colors: CoreTextGlyphColors?
        private var allColor: Bool

        init(font: CTFont, fallback: Bool) {
            self.font = font
            self.fallback = fallback
            self.allColor = CTFontGetSymbolicTraits(font).contains(.traitColorGlyphs)
        }

        func load(_ font: CTFont, colors: CoreTextGlyphColors?) {
            self.font = font
            self.colors = colors
            self.allColor = false
        }

        func measurements() -> FontFaceMetrics { CoreTextFontMetrics.measure(font) }

        func supports(_ units: UnsafePointer<UniChar>, count: Int, mode: Presentation) -> Bool {
            let required = mode.requiresColor(fallback: fallback)
            if let required, colors == nil, allColor != required { return false }
            var glyphs = (CGGlyph(0), CGGlyph(0))
            let covered = withUnsafeMutableBytes(of: &glyphs) {
                CTFontGetGlyphsForCharacters(font, units, $0.bindMemory(to: CGGlyph.self).baseAddress!, count)
            }
            guard covered else { return false }
            guard let required, let colors else { return true }
            return colors.contains(glyphs.0) == required
        }

        var usableForTextStyles: Bool {
            guard colors != nil else { return true }
            var letter: UniChar = 65, glyph: CGGlyph = 0
            return CTFontGetGlyphsForCharacters(font, &letter, &glyph, 1)
        }

    }

    private var styles = Array(repeating: ContiguousArray<Face>(), count: 4)

    private var cachedPrimaryMetrics: FontFaceMetrics?

    // Loading and resizing happen under the grid's writer lock. Aliases point
    // to the same Face, so only the canonical slot reloads and invalidates it.
    func load(_ style: UInt8, _ index: UInt16, _ font: CTFont, colors: CoreTextGlyphColors?) {
        face(style, index)!.load(font, colors: colors)
        if style == 0 && index == 0 { cachedPrimaryMetrics = nil }
    }

    func primaryMetrics() -> FontFaceMetrics {
        if let cachedPrimaryMetrics { return cachedPrimaryMetrics }
        let value = styles[0][0].measurements()
        cachedPrimaryMetrics = value
        return value
    }

    func count(_ style: UInt8) -> Int { styles[Int(style)].count }
    func append(_ face: Face, style: UInt8) { styles[Int(style)].append(face) }
    func face(_ style: UInt8, _ index: UInt16) -> Face? {
        let slots = styles[Int(style)]
        return slots.indices.contains(Int(index)) ? slots[Int(index)] : nil
    }

    /// A negative slot searches the style in priority order. A nonnegative slot
    /// tests an already selected face, including one reached through an alias.
    func match(_ style: UInt8, _ slot: Int32, _ scalar: UInt32, _ mode: UInt8) -> Int32 {
        let slots = styles[Int(style)]
        guard !slots.isEmpty, slot < Int32(slots.count), let mode = Presentation(rawValue: mode) else { return -1 }
        var pair = (UniChar(0), UniChar(0))
        return withUnsafeMutableBytes(of: &pair) { bytes in
            let units = bytes.bindMemory(to: UniChar.self).baseAddress!
            let length = CFStringGetSurrogatePairForLongCharacter(scalar, units) ? 2 : 1
            if slot >= 0 { return slots[Int(slot)].supports(units, count: length, mode: mode) ? slot : -1 }
            for index in slots.indices where slots[index].supports(units, count: length, mode: mode) {
                return Int32(index)
            }
            return -1
        }
    }
}

nonisolated extension CoreTextFontCollection {
    enum Style: UInt8 {
        case regular, bold, italic, boldItalic

        func enabled(in mask: UInt8) -> Bool {
            self != .regular && mask & (1 << (rawValue - 1)) != 0
        }
    }

    /// Prefer an already configured regular face over an unrelated system face.
    /// Retrying a mapping on the regular pass also retries transient discovery failures.
    static func resolveFallback(style: Style, sprite: Int32?, presentation: Presentation,
                                mapped: () -> Int32, loaded: (Style, Presentation) -> Int32, discover: () -> Int32) -> Int32 {
        func preferred(_ style: Style) -> Int32 {
            let override = mapped()
            if override >= 0 { return override }
            if let sprite { return sprite }
            return loaded(style, presentation)
        }
        if style != .regular {
            let styled = preferred(style)
            if styled >= 0 { return styled }
        }
        let regular = preferred(.regular)
        if regular >= 0 { return regular }
        let fallback = discover()
        if fallback >= 0 { return fallback }
        return loaded(.regular, .any)
    }

    /// A raster grid and a diagnostic grid resolve against the same style slots and native faces.
    struct Query {
        let scalar: UInt32
        let style: Style
        let sprite: Int32?
        let presentation: Presentation
    }

    static func lookup(_ query: Query, plan: FontGridPlan?, collection: () -> CoreTextFontCollection?,
                       mappedFace: ((CTFont?, [FontGridPlan.Key.Axis]) -> Int32)?, discover: () -> Int32) -> Int32 {
        let (scalar, style) = (query.scalar, query.style)
        let enabled = plan.map { style == .regular || style.enabled(in: $0.settings.enabled) } ?? true
        return resolveFallback(style: enabled ? style : .regular, sprite: query.sprite, presentation: query.presentation, mapped: {
            guard let plan, let mappedFace else { return -1 }
            let slot = plan.resolve(scalar, discovered: mappedFace, supports: { slot in
                (collection()?.match(0, slot, scalar, Presentation.any.rawValue) ?? -1) >= 0
            })
            return slot < 0 ? -1 : slot << 3
        }, loaded: { style, mode in
            let slot = collection()?.match(style.rawValue, -1, scalar, mode.rawValue) ?? -1
            return slot < 0 ? -1 : slot << 3 | Int32(style.rawValue)
        }, discover: discover)
    }

    enum StyleError: Error { case noTextFace, allocation }

    /// The raster payload supplies lazy loading and inserts a synthesized face.
    /// The collection owns priority, alias identity and the order of retries.
    func completeStyles(_ enabled: UInt8, prepare: (Face, Style, Style) throws -> Bool) throws {
        guard !styles.allSatisfy({ !$0.isEmpty }), !styles[0].isEmpty else { return }
        let regularFaces = styles[0]
        guard let regular = try regularFaces.first(where: { try prepare($0, .regular, .regular) && $0.usableForTextStyles }) else {
            throw StyleError.noTextFace
        }
        let bold = styles[Int(Style.bold.rawValue)].first
        for target in [Style.italic, .bold] where count(target.rawValue) == 0 {
            if target.enabled(in: enabled), try prepare(regular, target, target) { continue }
            append(regular, style: target.rawValue)
        }
        let target = Style.boldItalic
        guard count(target.rawValue) == 0 else { return }
        guard target.enabled(in: enabled) else { append(regular, style: target.rawValue); return }
        if let bold, try prepare(bold, .italic, target) { return }
        let italic = styles[Int(Style.italic.rawValue)][0]
        if try !prepare(italic, .bold, target) { append(italic, style: target.rawValue) }
    }

    static func styledCopy(_ font: CTFont, style: Style) -> CTFont {
        if style == .italic || style == .boldItalic {
            var skew = CGAffineTransform(a: 1, b: 0, c: 0.267949, d: 1, tx: 0, ty: 0)
            return CTFontCreateCopyWithAttributes(font, 0, &skew, nil)
        }
        return CTFontCreateCopyWithAttributes(font, 0, nil, nil)
    }
}
