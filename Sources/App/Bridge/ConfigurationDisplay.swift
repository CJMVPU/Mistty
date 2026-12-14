import Darwin

nonisolated enum ConfigurationAtomKind { case empty, boolean, signed, unsigned, float32, float64, text, flags, color, duration, padding, limit, blur, metricScale }

nonisolated struct ConfigAtom {
    var data = [UInt8]()
    var bits: UInt64 = 0
    var kind: ConfigurationAtomKind = .empty

    static func text(_ bytes: [UInt8]) -> Self { .init(data: bytes, kind: .text) }
}

nonisolated extension ConfigurationSchema {
    static func atom(_ field: ConfigField, in config: OptionGeneration) -> ConfigAtom {
        let input = field.input
        if input.kind == ConfigFieldKind.text {
            guard let text = config.text[field.order] ?? input.default_text else { return .init() }
            return .text(text)
        }
        if input.kind == .fontMetric {
            guard let metric = config.metrics[field.order] else { return .init() }
            switch metric.kind {
            case ConfigMetricKind.pixels: return .init(bits: UInt64(bitPattern: Int64(metric.value)), kind: .signed)
            case ConfigMetricKind.scale: return .init(bits: metric.value.bitPattern, kind: .metricScale)
            default: return .init(bits: 0, kind: .empty)
            }
        }
        var bits = config[field]
        if input.tagged_scalar {
            if bits == UInt32.max { return .init(bits: 0, kind: .empty) }
            switch input.kind {
            case ConfigFieldKind.cellColor, ConfigFieldKind.boldColor, ConfigFieldKind.rgb:
                let name: StaticString
                switch bits >> 24 {
                case 0: return .init(bits: bits, kind: .color)
                case 1: name = "cell-foreground"
                case 2: name = "cell-background"
                case 3: name = "bright"
                default: preconditionFailure("Invalid stored color tag")
                }
                return .text(name.withUTF8Buffer { Array($0) })
            default: break
            }
        }
        let kind: ConfigurationAtomKind
        switch input.kind {
        case ConfigFieldKind.limit: kind = .limit
        case ConfigFieldKind.blur: kind = .blur
        case ConfigFieldKind.rgb:
            kind = .color
            bits = UInt64(UInt32(truncatingIfNeeded: bits).byteSwapped >> 8)
        case ConfigFieldKind.duration: kind = .duration
        case ConfigFieldKind.padding: kind = .padding
        case ConfigFieldKind.flags:
            kind = .flags
            bits &= UInt64.max >> (64 - Int(input.width))
        case ConfigFieldKind.bool: kind = .boolean
        case ConfigFieldKind.signed:
            kind = .signed
            let shift = 64 - Int(input.width)
            bits = UInt64(bitPattern: Int64(bitPattern: bits << shift) >> shift)
        case ConfigFieldKind.unsigned: kind = .unsigned
        case ConfigFieldKind.float32: kind = .float32
        case ConfigFieldKind.float64: kind = .float64
        case ConfigFieldKind.enum, ConfigFieldKind.decoration:
            let index = (bits &- UInt64(bitPattern: Int64(input.enum_first))) & input.scalarMask
            return .text(input.choices[Int(index)])
        default: preconditionFailure("Unsupported scalar configuration field")
        }
        return .init(bits: bits, kind: kind)
    }
}

/// Borrows field values from an immutable generation while constructing the App display snapshot.
nonisolated struct ConfigurationDisplay {
    let config: OptionGeneration
    func field(_ name: String) -> ConfigField { ConfigurationStorage.descriptor(name) }

    func atom(_ key: String) -> ConfigAtom { ConfigurationSchema.atom(field(key), in: config) }
    func bits(_ key: String) -> UInt64 { atom(key).bits }
    func flag(_ key: String) -> Bool { bits(key) != 0 }
    func text(_ key: String) -> String? {
        let value = atom(key)
        return value.kind == .text ? configurationString(value.data) : nil
    }
    func colorValue(_ key: String) -> ConfigColor {
        let value = atom(key)
        return ConfigColor(
            r: UInt8(truncatingIfNeeded: value.bits >> 16),
            g: UInt8(truncatingIfNeeded: value.bits >> 8),
            b: UInt8(truncatingIfNeeded: value.bits)
        )
    }
    func optionalColor(_ key: String) -> ConfigColor? {
        let value = atom(key)
        guard value.kind != .empty else { return nil }
        return ConfigColor(
            r: UInt8(truncatingIfNeeded: value.bits >> 16),
            g: UInt8(truncatingIfNeeded: value.bits >> 8),
            b: UInt8(truncatingIfNeeded: value.bits)
        )
    }
    func position(_ key: String) -> Int16? {
        let value = atom(key)
        return value.kind == .empty ? nil : Int16(truncatingIfNeeded: value.bits)
    }
    func milliseconds(_ key: String) -> UInt { UInt(min(UInt64(UInt32.max), bits(key) / 1_000_000)) }
    func path(_ key: String) -> TerminalRuntime.ConfigPath? {
        guard let entry = config.paths[field(key).order]?.entries.first else { return nil }
        let resolved = configurationString(entry.bytes)
        guard !resolved.isEmpty else { return nil }
        return TerminalRuntime.ConfigPath(path: resolved, optional: entry.optional)
    }
}

nonisolated struct ConfigStorage {
    var metadata: ConfigMetadata = .init()
    var session: SessionDefaults = .init()
    var selection: SessionSelectionPolicy = .init()
    var background: ConfigColor = .init()
    var display: TerminalRuntime.ConfigSnapshot = .unloaded()
    var fontPlan: FontGridPlan?
    var font_points: Float = 0
}
