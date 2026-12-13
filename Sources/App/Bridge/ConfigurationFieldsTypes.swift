import Darwin

/// The editor, file parser, command line and replay share one field schema.
nonisolated enum ConfigurationSchema {
    typealias Bytes = UnsafeBufferPointer<UInt8>

    static func field(_ key: Bytes) -> ConfigField? {
        guard !key.isEmpty, key.allSatisfy({ $0 < 128 }) else { return nil }
        return NativeOptions.shared.byName[String(validating: key, as: UTF8.self)!]
    }

    private static func assign(_ field: ConfigField, value: Bytes?, config: OptionGeneration) -> OptionAssignment {
        let input = field.input
        if input.kind == .text {
            guard let value else { return .valueRequired }
            config.text[field.order] = value.isEmpty ? nil : Array(value)
            return .success
        }
        func store(_ bits: UInt64 = 0, reset: Bool = false) -> OptionAssignment {
            precondition(input.scalar_bytes > 0)
            var word = reset ? input.default_bits : bits
            if input.tagged_scalar && !reset && input.kind == ConfigFieldKind.signed {
                word &= UInt64.max >> (64 - Int(input.width))
            }
            config[field] = word
            return .success
        }
        if let value, value.isEmpty { return store(reset: true) }
        if input.kind == ConfigFieldKind.blur {
            if let blur = WindowBackgroundBlur.parse(value) { return store(UInt64(UInt16(bitPattern: blur.rawValue))) }
            if Int16(truncatingIfNeeded: config[field]) < 0 { config[field] = 0 }
            return .invalidValue
        }
        if input.kind == ConfigFieldKind.decoration {
            guard let decoration = WindowAppearance.decoration(value) else { return .invalidValue }
            return store(UInt64(decoration.rawValue))
        }
        if input.kind == ConfigFieldKind.bool {
            guard let value else { return store(1) }
            guard let enabled = boolean(value) else { return .invalidValue }
            return store(enabled ? 1 : 0)
        }
        guard let value else { return .valueRequired }
        switch input.kind {
        case ConfigFieldKind.rgb, ConfigFieldKind.cellColor, ConfigFieldKind.boldColor:
            let mode: TerminalColorSpecification.Mode = switch input.kind {
            case ConfigFieldKind.cellColor: .cell
            case ConfigFieldKind.boldColor: .bold
            default: .rgb
            }
            var rgb: UInt32 = 0
            guard let tag = try? TerminalColorSpecification.parse(value, mode: mode, packed: &rgb) else { return .invalidValue }
            if !input.tagged_scalar && input.kind == ConfigFieldKind.rgb { return store(UInt64(rgb.byteSwapped >> 8)) }
            return store(UInt64(tag) << 24 | UInt64(rgb))
        case ConfigFieldKind.duration:
            do { return store(try ConfigurationDuration.parse(value)) } catch { return error == .missing ? .valueRequired : .invalidValue }
        case ConfigFieldKind.limit:
            if value.elementsEqual("unlimited".utf8) { return store(UInt64.max >> (64 - Int(input.width))) }
            if let limit = integer(value, signed: false, width: input.width) { return store(limit) }
        case ConfigFieldKind.padding:
            guard let (first, second) = WindowAppearance.padding(value) else { return .invalidValue }
            return store(UInt64(second) << 32 | UInt64(first))
        case ConfigFieldKind.enum:
            if let ordinal = choiceIndex(value, in: input) { return store(UInt64(bitPattern: Int64(ordinal) + Int64(input.enum_first))) }
        case ConfigFieldKind.flags:
            if let mask = flags(value, in: input) { return store(mask) }
        case ConfigFieldKind.signed, ConfigFieldKind.unsigned:
            if let integer = integer(value, signed: input.kind == ConfigFieldKind.signed, width: input.width) { return store(integer) }
        case ConfigFieldKind.float32, ConfigFieldKind.float64:
            guard let text = floatText(value) else { return .invalidValue }
            if input.kind == ConfigFieldKind.float32, let number = Float(text) {
                return store(UInt64((number.isNaN ? Float.nan : number).bitPattern))
            }
            if input.kind == ConfigFieldKind.float64, let number = Double(text) {
                return store((number.isNaN ? Double.nan : number).bitPattern)
            }
        default: break
        }
        return .invalidValue
    }

    private static func boolean(_ value: Bytes) -> Bool? {
        switch Array(value) {
        case [49], [116], [84], Array("true".utf8): true
        case [48], [102], [70], Array("false".utf8): false
        default: nil
        }
    }

    private static func choiceIndex(_ value: Bytes, in input: ConfigFieldInput) -> Int? {
        input.choices.firstIndex { $0.elementsEqual(value) }
    }

    private static func flags(_ value: Bytes, in input: ConfigFieldInput) -> UInt64? {
        if let enabled = boolean(value) { return enabled ? UInt64.max >> (64 - Int(input.width)) : 0 }
        let names = input.choices
        var mask = input.flag_defaults
        for var part in value.split(separator: 44, omittingEmptySubsequences: false) {
            while part.first == 32 || part.first == 9 { part = part.dropFirst() }
            while part.last == 32 || part.last == 9 { part = part.dropLast() }
            let disabled = part.starts(with: "no-".utf8)
            let name = disabled ? part.dropFirst(3) : part
            guard let bit = names.firstIndex(where: { $0.elementsEqual(name) }) else { return nil }
            if disabled { mask &= ~(1 << bit) } else { mask |= 1 << bit }
        }
        return mask
    }

    private static func digit(_ byte: UInt8) -> UInt64? {
        switch byte {
        case 48...57: UInt64(byte - 48)
        case 65...70: UInt64(byte - 65 + 10)
        case 97...102: UInt64(byte - 97 + 10)
        default: nil
        }
    }

    static func integer(_ value: Bytes, signed: Bool, width: UInt8, inferRadix: Bool = true) -> UInt64? {
        let negative = value.first == 45
        var index = negative || value.first == 43 ? 1 : 0
        var radix: UInt64 = 10
        if inferRadix && index + 2 < value.count && value[index] == 48 {
            switch value[index + 1] {
            case 120, 88: radix = 16
            case 98, 66: radix = 2
            case 111, 79: radix = 8
            default: break
            }
            if radix != 10 { index += 2 }
        }
        guard index < value.count, value[index] != 95, value.last != 95 else { return nil }
        var number: UInt64 = 0
        for byte in value[index...] where byte != 95 {
            guard let digit = digit(byte), digit < radix else { return nil }
            let (product, multiplied) = number.multipliedReportingOverflow(by: radix)
            let (total, added) = product.addingReportingOverflow(digit)
            guard !multiplied, !added else { return nil }
            number = total
        }
        let maximum = UInt64.max >> (64 - Int(width))
        if signed {
            guard number <= maximum / 2 + (negative ? 1 : 0) else { return nil }
        } else if number > maximum || (negative && number != 0) { return nil }
        return negative ? 0 &- number : number
    }

    private static func appendFontAxis(_ bytes: Bytes, into axes: inout [RasterFontAxis]) -> OptionAssignment {
        if bytes.isEmpty { axes.removeAll(); return .success }
        guard let equal = bytes.firstIndex(of: 61) else { return .invalidValue }
        func trimmed(_ field: Slice<Bytes>) -> Bytes {
            var value = field
            while value.first == 32 || value.first == 9 { value = value.dropFirst() }
            while value.last == 32 || value.last == 9 { value = value.dropLast() }
            return .init(rebasing: value)
        }
        let tag = trimmed(bytes[..<equal])
        guard tag.count == 4, let number = floatText(trimmed(bytes[(equal + 1)...])), let value = Double(number) else { return .invalidValue }
        let id = tag.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        axes.append(.init(id: id, value: value.isNaN ? .nan : value))
        return .success
    }

    private static func fontMetric(_ value: Bytes) -> ConfigMetric? {
        if value.isEmpty { return .init(value: 0, kind: ConfigMetricKind.unset) }
        if value.last == 37 {
            guard let text = floatText(.init(rebasing: value.dropLast())), let raw = Double(text) else { return nil }
            let percent = raw.isNaN ? Double.nan : raw / 100
            return .init(value: percent <= -1 ? 0 : 1 + percent, kind: ConfigMetricKind.scale)
        }
        guard let bits = integer(value, signed: true, width: 32, inferRadix: false) else { return nil }
        return .init(value: Double(Int64(bitPattern: bits)), kind: ConfigMetricKind.pixels)
    }

    static func floatText(_ value: Bytes) -> String? {
        let sign = value.first == 43 || value.first == 45 ? 1 : 0
        let hex = sign + 2 <= value.count && value[sign] == 48 && (value[sign + 1] | 32) == 120
        let radix: UInt64 = hex ? 16 : 10
        for index in value.indices where value[index] == 95 {
            guard index > 0, index + 1 < value.count,
                  let previous = digit(value[index - 1]), previous < radix,
                  let next = digit(value[index + 1]), next < radix else { return nil }
        }
        guard value.allSatisfy({ $0 < 128 && $0 != 0 && $0 != 40 && $0 != 41 }) else { return nil }
        return String(validating: value.filter { $0 != 95 }, as: UTF8.self)
    }
}

nonisolated extension ConfigurationSchema {
    static func assign(key: Bytes, value: Bytes?,
                       isTheme: Bool, config: OptionGeneration) -> OptionAssignment {
        if isTheme, key.elementsEqual("palette".utf8) {
            guard let value else { return .valueRequired }
            if value.isEmpty {
                config.palette = .init()
            } else {
                var color: UInt32 = 0
                do { _ = try TerminalColorSpecification.parse(value, mode: .palette, packed: &color) } catch { return error == .overflow ? .overflow : .invalidValue }
                let index = Int(color >> 24)
                config.palette.set(color.byteSwapped >> 8, at: index)
            }
            return .success
        }
        guard let descriptor = field(key) else { return .invalidField }
        let input = descriptor.input
        if input.kind == ConfigFieldKind.bindings {
            guard let value else { return .valueRequired }
            return NativeBindingSet.configure(value, in: config)
        }
        if input.kind == ConfigFieldKind.link {
            guard let value, value.isEmpty else { return .notImplemented }
            config.links = false
            return .success
        }
        if input.kind == ConfigFieldKind.directory || input.kind == ConfigFieldKind.theme {
            guard let value else { return .valueRequired }
            if input.kind == .directory { return config.directory.assign(value) }
            return config.theme.assign(value)
        }
        if input.kind == .keyRemaps {
            guard let value, !value.isEmpty else { config.remaps = .init(); return .success }
            return config.remaps.assign(value)
        }
        if input.kind == ConfigFieldKind.sources {
            guard let value else { return .valueRequired }
            return config.inputs.assign(value)
        }
        if input.kind == ConfigFieldKind.boundaries {
            guard let value else { return .valueRequired }
            return config.boundaries.assign(value)
        }
        if input.kind == ConfigFieldKind.env {
            guard let value else { return .valueRequired }
            return config.environment.assign(value)
        }
        if input.kind == ConfigFieldKind.fontMap || input.kind == ConfigFieldKind.clipboardMap {
            guard let value else { return .valueRequired }
            if input.kind == .clipboardMap { return CodepointMapping.assign(value, clipboard: true, into: &config.clipboardMappings) }
            return CodepointMapping.assign(value, clipboard: false, into: &config.fontMappings)
        }
        if input.kind == ConfigFieldKind.path || input.kind == ConfigFieldKind.paths {
            guard let value else { return .valueRequired }
            ConfigurationPathList.set(value, multiple: input.kind == .paths, into: &config.paths[descriptor.order])
            return .success
        }
        if input.kind == ConfigFieldKind.fontAxes {
            guard let value else { return .valueRequired }
            return appendFontAxis(value, into: &config.fontAxes[descriptor.order, default: []])
        }
        if input.kind == ConfigFieldKind.quickSize {
            guard let value else { return .valueRequired }
            if value.isEmpty { config.quickSize = .init(); return .success }
            do {
                try config.quickSize.parse(value)
                return .success
            } catch {
                switch error {
                case .valueRequired: return .valueRequired
                case .invalidValue: return .invalidValue
                case .missingUnit: return .missingUnit
                case .tooManyArguments: return .tooManyArguments
                }
            }
        }
        if input.kind == ConfigFieldKind.command {
            guard let value else { return .valueRequired }
            if descriptor.order == NativeOptions.shared.initialCommand { return config.initialCommand.assign(value) }
            return config.command.assign(value)
        }
        if input.kind == ConfigFieldKind.scrollMultiplier {
            guard let value else { return .valueRequired }
            if value.isEmpty { config.scrollMultiplier = .init(precision: 1, discrete: 3); return .success }
            return config.scrollMultiplier.assign(value)
        }
        if input.kind == ConfigFieldKind.fontMetric {
            guard let value else { return .valueRequired }
            guard let adjustment = fontMetric(value) else { return .invalidFormat }
            config.metrics[descriptor.order] = adjustment
            return .success
        }
        if input.kind == ConfigFieldKind.strings {
            guard let value else { return .valueRequired }
            let replace = config.replaceFamilies.remove(descriptor.order) != nil
            if value.isEmpty { config.strings[descriptor.order] = nil } else {
                config.strings[descriptor.order, default: .init()].append(value, replacing: replace)
            }
            return .success
        }
        return assign(descriptor, value: value, config: config)
    }
}

nonisolated extension ScrollMultiplier {
    mutating func assign(_ bytes: ConfigurationSchema.Bytes) -> OptionAssignment {
        func number(_ bytes: ConfigurationSchema.Bytes) -> Double? {
            ConfigurationSchema.floatText(bytes).flatMap(Double.init)
        }
        var fields = ConfigurationFields(bytes: bytes)
        var next = self
        do {
            try fields.forEach { key, value in
                if key.elementsEqual("precision".utf8) {
                    guard let parsed = value.isEmpty ? 1 : number(value) else { return false }
                    next.precision = parsed
                } else if key.elementsEqual("discrete".utf8) {
                    guard let parsed = value.isEmpty ? 3 : number(value) else { return false }
                    next.discrete = parsed
                } else { return false }
                return true
            }
        } catch {
            switch error {
            case .unclosedQuote: return .unclosedQuote
            case .unfinishedEscape: return .unfinishedEscape
            case .illegalEscape: return .illegalEscape
            case .valueRequired: return .valueRequired
            case .invalid, .rejected:
                guard let value = number(bytes) else { return .invalidValue }
                next = .init(precision: value, discrete: value)
            }
        }
        self = next
        return .success
    }
}

nonisolated extension ConfigurationSchema {
    enum ScalarError: Int32 {
        case invalidCharacter = 1, overflow, nonFinite, belowMinimum, aboveMaximum
        case invalidValue, unclosedQuote, unfinishedEscape, illegalEscape, valueRequired

        var name: String {
            switch self {
            case .invalidCharacter: "InvalidCharacter"
            case .overflow: "Overflow"
            case .nonFinite: "NonFiniteNumber"
            case .belowMinimum: "NumberBelowMinimum"
            case .aboveMaximum: "NumberAboveMaximum"
            case .invalidValue: "InvalidValue"
            case .unclosedQuote: "UnclosedQuote"
            case .unfinishedEscape: "UnfinishedEscape"
            case .illegalEscape: "IllegalEscape"
            case .valueRequired: "ValueRequired"
            }
        }
    }

    static func scalarError(_ key: Bytes, raw: Bytes) -> ScalarError? {
        guard let input = field(key)?.input else { return nil }
        var text = raw[...]
        while text.first == 32 || text.first == 9 { text = text.dropFirst() }
        while text.last == 32 || text.last == 9 { text = text.dropLast() }
        if text.count >= 2 && text.first == 34 && text.last == 34 { text = text.dropFirst().dropLast() }
        guard !text.isEmpty else { return nil }
        let value = Bytes(rebasing: text)
        let rule = SettingsNumberRule(String(validating: key, as: UTF8.self) ?? "")
        func check(_ number: Double) -> ScalarError? {
            switch rule.violation(number) {
            case .nonFinite: .nonFinite
            case .below, .exclusiveMinimum, .automaticMinimum: .belowMinimum
            case .above: .aboveMaximum
            case nil: nil
            }
        }
        switch input.kind {
        case ConfigFieldKind.scrollMultiplier:
            var pair = ScrollMultiplier(precision: 1, discrete: 3)
            switch pair.assign(value) {
            case .success: return check(pair.precision) ?? check(pair.discrete)
            case .valueRequired: return .valueRequired
            case .unclosedQuote: return .unclosedQuote
            case .unfinishedEscape: return .unfinishedEscape
            case .illegalEscape: return .illegalEscape
            default: return .invalidValue
            }
        case ConfigFieldKind.signed, ConfigFieldKind.unsigned:
            let signed = input.kind == ConfigFieldKind.signed
            if let bits = integer(value, signed: signed, width: input.width, inferRadix: false) {
                return check(signed ? Double(Int64(bitPattern: bits)) : Double(bits))
            }
            let digits = value.dropFirst(value.first == 43 || value.first == 45 ? 1 : 0)
            guard !digits.isEmpty, digits.first != 95, digits.last != 95,
                  digits.allSatisfy({ $0 == 95 || (48...57).contains($0) }) else { return .invalidCharacter }
            return .overflow
        case ConfigFieldKind.float32:
            guard let number = floatText(value).flatMap(Float.init) else { return .invalidCharacter }
            return check(Double(number))
        case ConfigFieldKind.float64:
            guard let number = floatText(value).flatMap(Double.init) else { return .invalidCharacter }
            return check(number)
        default: return nil
        }
    }
}
