import CoreText
import Foundation

nonisolated struct FontCandidateRank {
    let score: UInt32
    let index: Int

    static func sort(_ ranks: inout [Self]) {
        ranks.withUnsafeMutableBufferPointer { buffer in
            PatternDefeatingSort(elements: buffer, precedes: { $0.score > $1.score }).sort()
        }
    }
}

nonisolated enum CoreTextFontRegistry {
    struct Request {
        let family, style: String?
        let scalar: UInt32
        let size: Float
        let bold, italic, monospace: Bool

        var descriptor: CTFontDescriptor {
            let attrs = NSMutableDictionary(capacity: 5)
            if let family { attrs[kCTFontFamilyNameAttribute as String] = family }
            if let style { attrs[kCTFontStyleNameAttribute as String] = style }
            if scalar > 0 {
                attrs[kCTFontCharacterSetAttribute as String] = CFCharacterSetCreateWithCharactersInRange(nil, CFRange(location: Int(scalar), length: 1))
            }
            if size > 0 { attrs[kCTFontSizeAttribute as String] = Int32(size.rounded()) }
            var symbolic: CTFontSymbolicTraits = []
            if bold { symbolic.insert(.traitBold) }
            if italic { symbolic.insert(.traitItalic) }
            if monospace { symbolic.insert(.traitMonoSpace) }
            if !symbolic.isEmpty {
                attrs[kCTFontTraitsAttribute as String] = NSDictionary(object: NSNumber(value: symbolic.rawValue), forKey: kCTFontSymbolicTrait as NSString)
            }
            return CTFontDescriptorCreateWithAttributes(attrs as CFDictionary)
        }

        var desiredStyles: [[UInt8]] {
            let names: [String]
            if let style {
                names = [style]
            } else {
                switch (bold, italic) {
                case (true, true): names = ["bold italic", "bold", "italic", "oblique"]
                case (true, false): names = ["bold", "upright"]
                case (false, true): names = ["italic", "regular", "oblique"]
                case (false, false): names = ["regular", "upright"]
                }
            }
            return names.map { asciiLowercase($0) }
        }
    }

    static func matches(
        _ request: Request, origin: (() -> CTFont?)?
    ) -> CFArray {
        // Core Text selects region-specific Han glyphs using the original face and system locale.
        if (0x4E00...0x9FFF).contains(request.scalar), let origin, let match = fallback(request.scalar, origin()) {
            return [match] as CFArray
        }
        let collection = CTFontCollectionCreateWithFontDescriptors(NSArray(object: request.descriptor) as CFArray, nil)
        let list = CTFontCollectionCreateMatchingFontDescriptors(collection)
        let count = list.map(CFArrayGetCount) ?? 0
        if count == 0, request.scalar > 0, let origin, let match = fallback(request.scalar, origin()) {
            return [match] as CFArray
        }
        guard let list else { return [] as CFArray }
        guard count > 1 else { return list }
        let styles = request.desiredStyles
        let units = request.scalar > 0 ? Unicode.Scalar(request.scalar).map { Array(String($0).utf16) } : nil
        var ranks = (0..<count).map { i in
            FontCandidateRank(score: score(descriptor(list, i), request, styles, units), index: i)
        }
        FontCandidateRank.sort(&ranks)
        return ranks.map { descriptor(list, $0.index) } as CFArray
    }

    static let bundledFamily = "LXGW WenKai Mono"

    static func isBundled(family: String?, style: String?) -> Bool {
        family.map { asciiLowercase($0) == asciiLowercase(bundledFamily) } == true
            && (style.map { asciiLowercase($0) == asciiLowercase("Medium") } ?? true)
    }

    static func listing(family: String?, style: String?, bold: Bool, italic: Bool) -> String {
        let request = Request(family: family, style: style, scalar: 0, size: 0, bold: bold, italic: italic, monospace: family == nil)
        let list = matches(request, origin: nil)
        var families: [String] = []
        var names: [String: [String]] = [:]
        func append(_ name: String, family: String) {
            if names[family] == nil { families.append(family) }
            names[family, default: []].append(name)
        }
        for index in 0..<CFArrayGetCount(list) {
            let font = candidate(list, index)
            let family = CTFontCopyAttribute(font, kCTFontFamilyNameAttribute) as? String ?? "unknown"
            append(CTFontCopyDisplayName(font) as String, family: family)
        }
        if !bold && !italic && isBundled(family: family ?? bundledFamily, style: style) {
            append("LXGWWenKaiMono-Medium (built-in)", family: bundledFamily)
        }
        func before(_ a: String, _ b: String) -> Bool { a.utf8.lexicographicallyPrecedes(b.utf8) }
        if family == nil { families.sort(by: before) }
        var output = ""
        for key in families {
            var faces = names[key]!
            if family == nil { faces.sort(by: before) }
            output += key + "\n"
            for face in faces { output += "  " + face + "\n" }
            output += "\n"
        }
        return output
    }

    static func firstMatch(_ request: Request) -> CTFont? {
        let list = matches(request, origin: nil)
        return CFArrayGetCount(list) > 0 ? candidate(list, 0) : nil
    }

    static func exact(_ name: String) -> CTFont? {
        let font = CTFontCreateWithName(name as CFString, 12, nil)
        let family = CTFontCopyFamilyName(font) as String
        guard family.utf8.count < 256, family.utf8.elementsEqual(name.utf8) else { return nil }
        return font
    }

    static func candidate(_ list: CFArray, _ index: Int) -> CTFont {
        // A repertoire filter selects candidates; remove it before loading the complete face.
        let full = CTFontDescriptorCreateCopyWithAttributes(descriptor(list, index), [kCTFontCharacterSetAttribute: NSNull()] as CFDictionary)
        return CTFontCreateWithFontDescriptor(full, 12, nil)
    }

    static func select(_ list: CFArray, scalar: UInt32, presentation: UInt8) -> CTFont? {
        guard let scalar = Unicode.Scalar(scalar) else { return nil }
        let units = Array(String(scalar).utf16)
        for index in 0..<CFArrayGetCount(list) {
            let font = candidate(list, index)
            if presentation != 0 && CTFontGetSymbolicTraits(font).contains(.traitColorGlyphs) != (presentation == 2) { continue }
            if covers(font, units) { return font }
        }
        return nil
    }

    private static func covers(_ font: CTFont, _ units: [UInt16]) -> Bool {
        var glyphs = (CGGlyph(0), CGGlyph(0))
        return withUnsafeMutableBytes(of: &glyphs) { raw in
            units.withUnsafeBufferPointer { CTFontGetGlyphsForCharacters(font, $0.baseAddress!, raw.bindMemory(to: CGGlyph.self).baseAddress!, $0.count) }
        }
    }

    private static func descriptor(_ list: CFArray, _ i: Int) -> CTFontDescriptor {
        Unmanaged<CTFontDescriptor>.fromOpaque(CFArrayGetValueAtIndex(list, i)).takeUnretainedValue()
    }

    private static func fallback(_ scalar: UInt32, _ original: CTFont?) -> CTFontDescriptor? {
        guard let original, let char = Unicode.Scalar(scalar) else { return nil }
        let text = String(char) as CFString
        let font = CTFontCreateForString(original, text, CFRange(location: 0, length: CFStringGetLength(text)))
        guard CTFontCopyPostScriptName(font) as String != "LastResort" else { return nil }
        return CTFontCopyFontDescriptor(font)
    }

    private static func asciiLowercase(_ s: String) -> [UInt8] {
        s.utf8.map { (65...90).contains($0) ? $0 + 32 : $0 }
    }

    private static func score(_ face: CTFontDescriptor, _ request: Request, _ styles: [[UInt8]], _ units: [UInt16]?) -> UInt32 {
        let font = CTFontCreateWithFontDescriptor(face, 12, nil)
        let traits = CTFontDescriptorCopyAttribute(face, kCTFontTraitsAttribute) as? NSDictionary
        let symbolic = CTFontSymbolicTraits(rawValue: (traits?[kCTFontSymbolicTrait] as? NSNumber)?.uint32Value ?? 0)
        var bold = symbolic.contains(.traitBold)
        var italic = symbolic.contains(.traitItalic)
        // OpenType head.macStyle and OS/2.fsSelection complement Core Text traits.
        if let table = CTFontCopyTable(font, 0x68656164, []), CFDataGetLength(table) >= 54 {
            let flags = word(table, 44)
            bold = bold || flags & 1 != 0
            italic = italic || flags & 2 != 0
        }
        if let table = CTFontCopyTable(font, 0x4F532F32, []), CFDataGetLength(table) >= 2 {
            let lengths = [78, 86, 96, 96, 96, 100]
            let version = Int(word(table, 0))
            if version < lengths.count, CFDataGetLength(table) >= lengths[version] {
                let flags = word(table, 62)
                bold = bold || flags & 32 != 0
                italic = italic || flags & 1 != 0
            }
        }
        if let axes = CTFontCopyAttribute(font, kCTFontVariationAxesAttribute) as? NSArray,
           let values = CTFontCopyAttribute(font, kCTFontVariationAttribute) as? NSDictionary {
            var hasItalicAxis = false
            for case let axis as NSDictionary in axes {
                guard let id = axis[kCTFontVariationAxisIdentifierKey] as? NSNumber,
                      let name = axis[kCTFontVariationAxisNameKey] as? String,
                      let val = (values[id] as? NSNumber) ?? (axis[kCTFontVariationAxisDefaultValueKey] as? NSNumber) else { continue }
                switch name {
                case "wght": bold = val.doubleValue > 600
                case "ital":
                    italic = val.doubleValue > 0.5
                    hasItalicAxis = true
                case "slnt" where !hasItalicAxis: italic = val.doubleValue <= -5
                default: break
                }
            }
        }

        let name = CTFontDescriptorCopyAttribute(face, kCTFontStyleNameAttribute) as? String ?? ""
        let style = name.utf8.count < 128 ? asciiLowercase(name) : []
        var unmatched = style.count
        for token in styles where token.isEmpty || style.firstRange(of: token) != nil {
            unmatched = max(0, unmatched - token.count)
        }
        var rank = UInt32(clamping: min(CTFontGetGlyphCount(font), 65535)) | UInt32(255 - unmatched) << 16
        if bold == request.bold { rank |= 1 << 24 }
        if italic == request.italic { rank |= 1 << 25 }
        if style == styles[0] { rank |= 1 << 26 }
        if symbolic.contains(.traitMonoSpace) { rank |= 1 << 27 }
        if let units, covers(font, units) { rank |= 1 << 28 }
        return rank
    }

    private static func word(_ data: CFData, _ offset: Int) -> UInt16 {
        let bytes = CFDataGetBytePtr(data)!
        return UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1])
    }
}

/// Configured font families, style policy and ordered codepoint overrides for a grid.
/// Own the original bytes so differently spelled Unicode family names remain distinct.
nonisolated final class FontGridPlan {
    struct Key: Hashable {
        struct Axis: Hashable {
            let id: UInt32
            let value: Double
        }

        let family, style: Data?
        let scalar: UInt32
        let size: Float
        let bold, italic, monospace: Bool
        let axes: [Axis]
    }

    struct Rule: Hashable {
        let first, last: UInt32
        let key: Key
    }

    struct Metric: Hashable {
        let field: UInt8
        let percent: Bool
        let value: Double

        var modifier: FontMetricModifier { .init(field: field, percent: percent, value: value) }
    }

    struct Settings: Hashable {
        var metrics: [Metric] = []
        var families = Array(repeating: [Key](), count: 4)
        var rules: [Rule] = []
        var synthetic: UInt8 = 7
        var enabled: UInt8 = 7
    }

    enum Selection {
        case system(CTFont, [Key.Axis], fallback: Bool)
        case bundled(CTFont, variant: CoreTextFontCollection.Style, fallback: Bool)
        case completeStyles
        case symbols(CTFont)
        case missing(Data)
    }

    enum Failure: Error { case invalidText, registration, fontData }

    private(set) var settings: Settings
    var rules: [Rule] { settings.rules }

    let resources: FontResources?

    init(settings: Settings = Settings(), resources: FontResources? = nil) {
        self.settings = settings
        self.resources = resources
    }

    func append(_ family: Key, to style: CoreTextFontCollection.Style) { settings.families[Int(style.rawValue)].append(family) }

    // Store regular collection slots. A negative result means that discovery found no face.
    private var slots: [Key: Int32] = [:]

    func append(_ rule: Rule) { settings.rules.append(rule) }

    /// The configuration shares its immutable rows across sizes. Raster slots belong to one grid.
    func forGrid() -> FontGridPlan {
        FontGridPlan(settings: settings, resources: resources)
    }

    /// Produce the same initial collection for shaping, rasterization and diagnostic lookup.
    func populate(points: Float, _ accept: (CoreTextFontCollection.Style, Selection) -> Bool) throws(Failure) {
        typealias Style = CoreTextFontCollection.Style
        let styles: [Style] = [.regular, .bold, .italic, .boldItalic]
        guard let bundled = resources?.bundled else { throw .fontData }
        for style in styles {
            for key in settings.families[Int(style.rawValue)] {
                guard let request = key.request(points: points, style: style) else { throw .invalidText }
                let selection: Selection
                if CoreTextFontRegistry.isBundled(family: request.family, style: request.style) {
                    selection = .bundled(bundled, variant: request.style == nil ? style : .regular, fallback: false)
                } else if let font = CoreTextFontRegistry.firstMatch(request) {
                    selection = .system(font, key.axes, fallback: false)
                } else if request.style != nil,
                          CoreTextFontRegistry.isBundled(family: request.family, style: nil) {
                    selection = .bundled(bundled, variant: style, fallback: false)
                } else if request.style != nil,
                          let fallback = key.request(points: points, style: style, ignoringExplicitStyle: true),
                          let font = CoreTextFontRegistry.firstMatch(fallback) {
                    // Explicit font-style not present in the chosen family: fall back to the
                    // same family's default face instead of discarding the chosen font-family.
                    selection = .system(font, key.axes, fallback: false)
                } else if style != .regular && !key.axes.isEmpty,
                          let regular = key.request(points: points, style: .regular), let font = CoreTextFontRegistry.firstMatch(regular) {
                    // Variable faces can express a style through an axis without advertising symbolic traits.
                    selection = .system(font, key.axes, fallback: false)
                } else {
                    selection = .missing(key.family ?? Data())
                }
                guard accept(style, selection) else { throw .registration }
            }
        }
        guard accept(.regular, .completeStyles) else { throw .registration }
        for style in styles {
            guard accept(style, .bundled(bundled, variant: style, fallback: true)) else { throw .registration }
        }
        guard let symbols = resources?.symbols else { throw .fontData }
        guard accept(.regular, .symbols(symbols)) else { throw .registration }
        let emoji = "Apple Color Emoji"
        let request = CoreTextFontRegistry.Request(family: emoji, style: nil, scalar: 0, size: 0, bold: false, italic: false, monospace: false)
        if let font = CoreTextFontRegistry.exact(emoji) ?? CoreTextFontRegistry.firstMatch(request) {
            guard accept(.regular, .system(font, [], fallback: true)) else { throw .registration }
        }
    }

    func resolve(_ scalar: UInt32, discovered: (CTFont?, [Key.Axis]) -> Int32,
                 supports: (Int32) -> Bool) -> Int32 {
        guard let key = rules.last(where: { $0.first <= scalar && scalar <= $0.last })?.key else { return -1 }
        let slot: Int32
        if let cached = slots[key] {
            slot = cached
        } else {
            guard let request = key.request() else { return -1 }
            guard let font = CoreTextFontRegistry.firstMatch(request) else {
                _ = discovered(nil, [])
                slots[key] = -1
                return -1
            }
            slot = discovered(font, key.axes)
            guard slot >= 0 else { return -1 }
            slots[key] = slot
        }
        return slot >= 0 && supports(slot) ? slot : -1
    }
}

nonisolated extension FontGridPlan.Key {
    func request(points: Float? = nil, style target: CoreTextFontCollection.Style? = nil,
                 ignoringExplicitStyle: Bool = false) -> CoreTextFontRegistry.Request? {
        let familyName = family.flatMap { String(data: $0, encoding: .utf8) }
        let styleName = ignoringExplicitStyle ? nil : style.flatMap { String(data: $0, encoding: .utf8) }
        guard family == nil || familyName != nil, ignoringExplicitStyle || style == nil || styleName != nil else { return nil }
        let boldTrait = target.map { styleName == nil && ($0 == .bold || $0 == .boldItalic) } ?? bold
        let italicTrait = target.map { styleName == nil && ($0 == .italic || $0 == .boldItalic) } ?? italic
        return .init(family: familyName, style: styleName, scalar: scalar, size: points ?? size,
                     bold: boldTrait, italic: italicTrait, monospace: monospace)
    }
}
