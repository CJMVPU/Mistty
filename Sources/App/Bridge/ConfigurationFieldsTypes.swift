import Darwin

/// The editor, file parser, command line and replay share one field schema.
nonisolated enum ConfigurationSchema {
    typealias Bytes = UnsafeBufferPointer<UInt8>

    static func field(_ key: Bytes, in fields: UnsafeBufferPointer<ConfigField>) -> ConfigField? {
        guard let start = key.baseAddress, !key.isEmpty else { return nil }
        var lower = 0, upper = fields.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            let field = fields[middle]
            let length = strlen(field.key)
            let comparison = memcmp(start, field.key, min(length, key.count))
            if comparison == 0 && key.count == length { return field }
            if comparison < 0 || (comparison == 0 && key.count < length) { upper = middle } else { lower = middle + 1 }
        }
        return nil
    }

    static func assign(_ input: ConfigFieldInput, value: Bytes?, config: UnsafeMutableRawPointer, context: UnsafeMutableRawPointer) -> Int32 {
        if input.kind == ConfigFieldKind.text {
            guard let value else { return 2 }
            let destination = (config + input.offset).assumingMemoryBound(to: LaunchArg.self)
            if value.isEmpty {
                destination.pointee = input.default_text
                return 0
            }
            let write = context.assumingMemoryBound(to: OptionWrite.self)
            guard let copy = write.pointee.allocate_text(context, value.count + 1) else { return 7 }
            copy.initialize(from: value.baseAddress!, count: value.count)
            copy[value.count] = 0
            destination.pointee = .init(bytes: UnsafePointer(copy), count: value.count)
            return 0
        }
        func store(_ bits: UInt64 = 0, reset: Bool = false) -> Int32 {
            precondition(input.scalar_bytes > 0)
            var word = reset ? input.default_bits : bits
            if input.tagged_scalar && !reset && input.kind == ConfigFieldKind.signed {
                word &= UInt64.max >> (64 - Int(input.width))
            }
            withUnsafeBytes(of: &word) {
                config.advanced(by: input.offset).copyMemory(from: $0.baseAddress!, byteCount: Int(input.scalar_bytes))
            }
            return 0
        }
        if let value, value.isEmpty { return store(reset: true) }
        if input.kind == ConfigFieldKind.blur {
            let slot = config.advanced(by: input.offset).assumingMemoryBound(to: Int16.self)
            if let blur = WindowBackgroundBlur.parse(value) { slot.pointee = blur.rawValue; return 0 }
            slot.pointee = max(0, slot.pointee)
            return 3
        }
        if input.kind == ConfigFieldKind.decoration {
            guard let decoration = WindowAppearance.decoration(value) else { return 3 }
            return store(UInt64(decoration.rawValue))
        }
        if input.kind == ConfigFieldKind.bool {
            guard let value else { return store(1) }
            guard let enabled = boolean(value) else { return 3 }
            return store(enabled ? 1 : 0)
        }
        guard let value else { return 2 }
        switch input.kind {
        case ConfigFieldKind.rgb, ConfigFieldKind.cellColor, ConfigFieldKind.boldColor:
            let mode: TerminalColorSpecification.Mode = switch input.kind {
            case ConfigFieldKind.cellColor: .cell
            case ConfigFieldKind.boldColor: .bold
            default: .rgb
            }
            var rgb: UInt32 = 0
            guard let tag = try? TerminalColorSpecification.parse(value, mode: mode, packed: &rgb) else { return 3 }
            if !input.tagged_scalar && input.kind == ConfigFieldKind.rgb { return store(UInt64(rgb.byteSwapped >> 8)) }
            return store(UInt64(tag) << 24 | UInt64(rgb))
        case ConfigFieldKind.duration:
            do { return store(try ConfigurationDuration.parse(value)) } catch { return error == .missing ? 2 : 3 }
        case ConfigFieldKind.limit:
            if value.elementsEqual("unlimited".utf8) { return store(UInt64.max >> (64 - Int(input.width))) }
            if let limit = integer(value, signed: false, width: input.width) { return store(limit) }
        case ConfigFieldKind.padding:
            guard let (first, second) = WindowAppearance.padding(value) else { return 3 }
            return store(UInt64(second) << 32 | UInt64(first))
        case ConfigFieldKind.enum:
            if let ordinal = choiceIndex(value, in: input) { return store(UInt64(bitPattern: Int64(ordinal) + Int64(input.enum_first))) }
        case ConfigFieldKind.flags:
            if let mask = flags(value, in: input) { return store(mask) }
        case ConfigFieldKind.signed, ConfigFieldKind.unsigned:
            if let integer = integer(value, signed: input.kind == ConfigFieldKind.signed, width: input.width) { return store(integer) }
        case ConfigFieldKind.float32, ConfigFieldKind.float64:
            guard let text = floatText(value) else { return 3 }
            if input.kind == ConfigFieldKind.float32, let number = Float(text) {
                return store(UInt64((number.isNaN ? Float.nan : number).bitPattern))
            }
            if input.kind == ConfigFieldKind.float64, let number = Double(text) {
                return store((number.isNaN ? Double.nan : number).bitPattern)
            }
        default: break
        }
        return 3
    }

    private static func boolean(_ value: Bytes) -> Bool? {
        switch Array(value) {
        case [49], [116], [84], Array("true".utf8): true
        case [48], [102], [70], Array("false".utf8): false
        default: nil
        }
    }

    static func choices(_ input: ConfigFieldInput) -> [Bytes] {
        var result: [Bytes] = []
        var offset = 0
        while offset < input.choices_len {
            let start = input.choices + offset
            let length = strlen(start)
            result.append(.init(start: UnsafeRawPointer(start).assumingMemoryBound(to: UInt8.self), count: length))
            offset += length + 1
        }
        return result
    }

    private static func choiceIndex(_ value: Bytes, in input: ConfigFieldInput) -> Int? {
        var offset = 0, index = 0
        while offset < input.choices_len {
            let name = input.choices + offset
            let length = strlen(name)
            if length == value.count && memcmp(name, value.baseAddress!, length) == 0 { return index }
            offset += length + 1
            index += 1
        }
        return nil
    }

    private static func flags(_ value: Bytes, in input: ConfigFieldInput) -> UInt64? {
        if let enabled = boolean(value) { return enabled ? UInt64.max >> (64 - Int(input.width)) : 0 }
        let names = choices(input)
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

    private static func appendFontAxis(_ bytes: Bytes, into slot: UnsafeMutablePointer<ConfigAxes>) -> Int32 {
        if bytes.isEmpty {
            free(slot.pointee.axes)
            slot.pointee = .init()
            return 0
        }
        guard let equal = bytes.firstIndex(of: 61) else { return 3 }
        func trimmed(_ field: Slice<Bytes>) -> Bytes {
            var value = field
            while value.first == 32 || value.first == 9 { value = value.dropFirst() }
            while value.last == 32 || value.last == 9 { value = value.dropLast() }
            return .init(rebasing: value)
        }
        let tag = trimmed(bytes[..<equal])
        guard tag.count == 4, let number = floatText(trimmed(bytes[(equal + 1)...])), let value = Double(number) else { return 3 }
        if slot.pointee.count == slot.pointee.capacity {
            let stride = MemoryLayout<RasterFontAxis>.stride
            guard slot.pointee.capacity <= Int.max / stride / 2 else { return 7 }
            let capacity = max(4, 2 * slot.pointee.capacity)
            guard let raw = realloc(slot.pointee.axes, capacity * stride) else { return 7 }
            slot.pointee.axes = raw.bindMemory(to: RasterFontAxis.self, capacity: capacity)
            slot.pointee.capacity = capacity
        }
        let id = tag.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        slot.pointee.axes[slot.pointee.count] = .init(id: id, value: value.isNaN ? .nan : value)
        slot.pointee.count += 1
        return 0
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
    static func assign(key: Bytes, value: Bytes?, fields: UnsafeBufferPointer<ConfigField>,
                       palette: UnsafePointer<ConfigPaletteTarget>?, config: UnsafeMutableRawPointer, context: UnsafeMutableRawPointer) -> Int32 {
        if let palette, key.elementsEqual("palette".utf8) {
            guard let value else { return 2 }
            let target = palette.pointee
            if value.isEmpty {
                target.colors.update(from: target.defaults, count: 256)
                target.mask.update(repeating: 0, count: 4)
            } else {
                var color: UInt32 = 0
                do { _ = try TerminalColorSpecification.parse(value, mode: .palette, packed: &color) } catch { return error == .overflow ? 14 : 3 }
                let index = Int(color >> 24)
                target.colors[index] = color.byteSwapped >> 8
                target.mask[index >> 6] |= 1 << (index & 63)
            }
            return 0
        }
        guard let input = field(key, in: fields)?.input else { return 1 }
        if input.kind == ConfigFieldKind.bindings {
            guard let value else { return 2 }
            let slot = (config + input.offset).assumingMemoryBound(to: NativeBindingSet.Handle.self)
            return NativeBindingSet.configure(value, slot: slot)
        }
        if input.kind == ConfigFieldKind.link {
            guard let value, value.isEmpty else { return 13 }
            (config + input.offset).storeBytes(of: false, as: Bool.self)
            return 0
        }
        if input.kind == ConfigFieldKind.directory || input.kind == ConfigFieldKind.theme {
            guard let value else { return 2 }
            let field = config + input.offset
            if input.kind == ConfigFieldKind.directory { return field.assumingMemoryBound(to: ConfigDirectory.self).pointee.assign(value) }
            return field.assumingMemoryBound(to: ConfigTheme.self).pointee.assign(value)
        }
        if input.kind == ConfigFieldKind.keyRemaps {
            let slot = (config + input.offset).assumingMemoryBound(to: ConfigKeyRemaps.self)
            guard let value, !value.isEmpty else { slot.pointee = .init(); return 0 }
            return slot.pointee.assign(value) == 0 ? 0 : 3
        }
        if input.kind == ConfigFieldKind.sources {
            guard let value else { return 2 }
            return ConfigurationInitialInputs.assign(value, into: (config + input.offset).assumingMemoryBound(to: ConfigSourcesField.self))
        }
        if input.kind == ConfigFieldKind.boundaries {
            guard let value else { return 2 }
            return (config + input.offset).assumingMemoryBound(to: ConfigBoundaries.self).pointee.assign(value)
        }
        if input.kind == ConfigFieldKind.env {
            guard let value else { return 2 }
            return ConfigurationEnvironment.assign(value, into: (config + input.offset).assumingMemoryBound(to: UnsafeMutableRawPointer?.self))
        }
        if input.kind == ConfigFieldKind.fontMap || input.kind == ConfigFieldKind.clipboardMap {
            guard let value else { return 2 }
            return CodepointMapping.assign(value, clipboard: input.kind == ConfigFieldKind.clipboardMap,
                                           into: (config + input.offset).assumingMemoryBound(to: ConfigMappings.self))
        }
        if input.kind == ConfigFieldKind.path || input.kind == ConfigFieldKind.paths {
            guard let value else { return 2 }
            let slot = config.advanced(by: input.offset).assumingMemoryBound(to: ConfigPaths.self)
            ConfigurationPathList.set(value, multiple: input.kind == ConfigFieldKind.paths, into: slot)
            return 0
        }
        if input.kind == ConfigFieldKind.fontAxes {
            guard let value else { return 2 }
            return appendFontAxis(value, into: config.advanced(by: input.offset).assumingMemoryBound(to: ConfigAxes.self))
        }
        if input.kind == ConfigFieldKind.quickSize {
            guard let value else { return 2 }
            let slot = config.advanced(by: input.offset).assumingMemoryBound(to: ConfigQuickTerminalSize.self)
            if value.isEmpty { slot.pointee = .init(); return 0 }
            switch configParseQuickTerminalSize(value.baseAddress!, value.count, slot) {
            case 0: return 0
            case 1: return 2
            case 3: return 5
            case 4: return 6
            default: return 3
            }
        }
        if input.kind == ConfigFieldKind.command {
            guard let value else { return 2 }
            return (config + input.offset).assumingMemoryBound(to: LaunchCommand.self).pointee.assign(value)
        }
        if input.kind == ConfigFieldKind.scrollMultiplier {
            guard let value else { return 2 }
            let slot = (config + input.offset).assumingMemoryBound(to: ScrollMultiplier.self)
            if value.isEmpty { slot.pointee = .init(precision: 1, discrete: 3); return 0 }
            return slot.pointee.assign(value)
        }
        if input.kind == ConfigFieldKind.fontMetric {
            guard let value else { return 2 }
            guard let adjustment = fontMetric(value) else { return 4 }
            config.advanced(by: input.offset).assumingMemoryBound(to: ConfigMetric.self).pointee = adjustment
            return 0
        }
        if input.kind == ConfigFieldKind.strings {
            guard let value else { return 2 }
            let slot = config.advanced(by: input.offset).assumingMemoryBound(to: ConfigStrings.self)
            setConfigurationString(slot, value.baseAddress!, value.count)
            if value.isEmpty { slot.pointee.overwrite_next = false }
            return 0
        }
        return assign(input, value: value, config: config, context: context)
    }
}

nonisolated extension ScrollMultiplier {
    mutating func assign(_ bytes: ConfigurationSchema.Bytes) -> Int32 {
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
            case .unclosedQuote: return 8
            case .unfinishedEscape: return 9
            case .illegalEscape: return 10
            case .valueRequired: return 2
            case .invalid, .rejected:
                guard let value = number(bytes) else { return 3 }
                next = .init(precision: value, discrete: value)
            }
        }
        self = next
        return 0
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

    static func scalarError(_ key: Bytes, raw: Bytes, fields: UnsafeBufferPointer<ConfigField>) -> ScalarError? {
        guard let input = field(key, in: fields)?.input else { return nil }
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
            case 0: return check(pair.precision) ?? check(pair.discrete)
            case 2: return .valueRequired
            case 8: return .unclosedQuote
            case 9: return .unfinishedEscape
            case 10: return .illegalEscape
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
