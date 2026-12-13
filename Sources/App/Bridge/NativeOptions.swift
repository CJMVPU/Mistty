/// Declaration order is also the stable storage index. Lookup and serialization
/// share one immutable schema, independent of the platform memory layout.
nonisolated final class NativeOptions: Sendable {
    static let shared = NativeOptions()
    let fields: [ConfigField]
    let byName: [String: ConfigField]
    let defaults: [UInt64]
    let paths: [ConfigField]
    let initialCommand: Int

    struct Field {
        let name: StaticString
        let input: ConfigFieldInput

        init(_ name: StaticString, _ kind: ConfigFieldKind, bytes: UInt8 = 0, width: UInt8 = 0,
             first: Int32 = 0, mask: UInt64 = 0, bits: UInt64 = 0, tagged: Bool = false, suggest: Bool = false,
             choices: StaticString? = nil, text: StaticString? = nil) {
            self.name = name
            let names = choices.map { $0.withUTF8Buffer { $0.split(separator: 0).map(Array.init) } } ?? []
            input = .init(choices: names, kind: kind, enum_first: first, width: width,
                          scalar_bytes: bytes, suggest_choices: suggest, tagged_scalar: tagged, flag_defaults: mask,
                          default_text: text.map { $0.withUTF8Buffer { Array($0) } }, default_bits: bits)
        }
    }

    private init() {
        let fields = Self.definitions.enumerated().map { index, field in
            ConfigField(input: field.input, order: index, key: field.name.description)
        }
        self.fields = fields
        byName = Dictionary(uniqueKeysWithValues: fields.map { ($0.key, $0) })
        defaults = fields.map { $0.input.scalar_bytes == 0 ? 0 : $0.input.default_bits & $0.input.scalarMask }
        paths = fields.filter { $0.input.kind == .path || $0.input.kind == .paths }
        initialCommand = byName["initial-command"]!.order
    }
}

nonisolated struct ConfigurationPalette: Equatable {
    static let defaults = Array(UnsafeBufferPointer(start: TerminalGridResources.shared.builtIn, count: 256))
    private(set) var colors = defaults
    private(set) var mask = [UInt64](repeating: 0, count: 4)

    mutating func set(_ color: UInt32, at index: Int) {
        colors[index] = color
        mask[index >> 6] |= 1 << (index & 63)
    }
}

nonisolated enum ConfigFieldKind: Sendable {
    case bool, signed, unsigned, float32, float64, `enum`, text, strings, flags, rgb
    case cellColor, boldColor, duration, padding, fontMetric, limit, blur, decoration
    case quickSize, fontAxes, scrollMultiplier, command, path, paths, fontMap, clipboardMap
    case env, sources, boundaries, keyRemaps, directory, theme, link, bindings
}

nonisolated enum ConfigMetricKind { case unset, pixels, scale }

nonisolated struct ConfigMetric {
    var value: Double = 0
    var kind = ConfigMetricKind.unset
}

nonisolated struct ConfigTheme {
    var light: [UInt8]?
    var dark: [UInt8]?
}

nonisolated struct ConfigFieldInput: Sendable {
    var scalarMask: UInt64 {
        precondition((1...8).contains(scalar_bytes))
        return UInt64.max >> (64 - Int(scalar_bytes) * 8)
    }

    var choices: [[UInt8]] = []
    let kind: ConfigFieldKind
    var enum_first: Int32 = 0
    var width: UInt8 = 0
    var scalar_bytes: UInt8 = 0
    var suggest_choices: Bool = false
    var tagged_scalar: Bool = false
    var flag_defaults: UInt64 = 0
    var default_text: [UInt8]?
    var default_bits: UInt64 = 0
}

nonisolated struct ConfigField: Sendable {
    let input: ConfigFieldInput
    let order: Int
    let key: String
}
