import Foundation
import GhosttyKit

/// Borrows immutable descriptors and the parsed configuration for one read.
/// Compound values may emit several lines. Swift owns the accumulated bytes.
nonisolated struct SettingsValues {
    let config: ghostty_config_t
    private let fields: UnsafeBufferPointer<ghostty_config_field_s>

    init(_ config: ghostty_config_t, _ metadata: ghostty_config_metadata_s) {
        self.config = config
        fields = .init(start: metadata.fields, count: metadata.field_count)
    }

    private func field(named name: String) -> ghostty_config_field_s? {
        var name = name
        return name.withUTF8 { ConfigurationSchema.field($0, in: fields) }
    }

    private typealias Kind = ConfigurationAtomKind

    /// Source routing changes when a legacy file is imported. Compare its effective values
    /// in both themes, including compound settings with type-specific equivalence rules.
    func hasSameSettings(as other: Self) -> Bool {
        fields.allSatisfy { field in
            if strcmp(field.key, "config-file") == 0 || strcmp(field.key, "config-default-files") == 0 { return true }
            return matches(field, other)
        }
    }

    private func strings(_ field: ghostty_config_field_s) -> UnsafeMutableRawPointer? {
        config.advanced(by: field.input.offset).assumingMemoryBound(to: ghostty_config_strings_s.self).pointee.owner
    }

    private func keyRemaps(_ field: ghostty_config_field_s) -> ghostty_config_key_remaps_s {
        (config + field.input.offset).load(as: ghostty_config_key_remaps_s.self)
    }

    private func inputs(_ field: ghostty_config_field_s) -> [ConfigurationInitialInputs.Row] {
        let owner = (config + field.input.offset).load(as: ghostty_config_sources_field_s.self).owner
        return owner.map { ConfigurationInitialInputs.borrow($0).rows } ?? []
    }

    private func boundaries(_ field: ghostty_config_field_s) -> ghostty_config_boundaries_s {
        (config + field.input.offset).load(as: ghostty_config_boundaries_s.self)
    }

    private func mappings(_ field: ghostty_config_field_s) -> [CodepointMapping.Row] {
        let owner = (config + field.input.offset).load(as: ghostty_config_mappings_s.self).owner
        return owner.map { CodepointMapping.Store.borrow($0).rows } ?? []
    }

    private func paths(_ field: ghostty_config_field_s) -> UnsafeMutableRawPointer? {
        config.advanced(by: field.input.offset).assumingMemoryBound(to: ghostty_config_paths_s.self).pointee.owner
    }

    private func fontAxes(_ field: ghostty_config_field_s) -> UnsafeBufferPointer<ghostty_font_axis_s> {
        let slot = config.advanced(by: field.input.offset).assumingMemoryBound(to: ghostty_config_axes_s.self).pointee
        return .init(start: slot.axes, count: slot.count)
    }

    private func command(_ field: ghostty_config_field_s) -> ghostty_launch_command_s {
        (config + field.input.offset).assumingMemoryBound(to: ghostty_launch_command_s.self).pointee
    }

    private func scrollMultiplier(_ field: ghostty_config_field_s) -> ghostty_scroll_multiplier_s {
        (config + field.input.offset).assumingMemoryBound(to: ghostty_scroll_multiplier_s.self).pointee
    }

    private func quickSize(_ field: ghostty_config_field_s) -> QuickTerminalSize {
        .init(from: config.advanced(by: field.input.offset).assumingMemoryBound(to: ghostty_config_quick_terminal_size_s.self).pointee)
    }

    private func atom(_ field: ghostty_config_field_s) -> ghostty_config_atom_s {
        ConfigurationSchema.atom(field, in: config)
    }

    private func matches(_ field: ghostty_config_field_s, _ other: Self) -> Bool {
        if field.input.kind == GHOSTTY_CONFIG_INPUT_STRINGS { return equalConfigurationStrings(strings(field), other.strings(field)) }
        if field.input.kind == GHOSTTY_CONFIG_INPUT_BINDINGS {
            return NativeBindingSet.read(config).matches(NativeBindingSet.read(other.config))
        }
        if field.input.kind == GHOSTTY_CONFIG_INPUT_LINK {
            return (config + field.input.offset).load(as: Bool.self) == (other.config + field.input.offset).load(as: Bool.self)
        }
        if field.input.kind == GHOSTTY_CONFIG_INPUT_DIRECTORY {
            let a = (config + field.input.offset).load(as: ghostty_config_directory_s.self), b = (other.config + field.input.offset).load(as: ghostty_config_directory_s.self)
            return a.tag == b.tag && a.path.configBytes.elementsEqual(b.path.configBytes)
        }
        if field.input.kind == GHOSTTY_CONFIG_INPUT_THEME {
            let a = (config + field.input.offset).load(as: ghostty_config_theme_s.self), b = (other.config + field.input.offset).load(as: ghostty_config_theme_s.self)
            return (a.light.bytes == nil) == (b.light.bytes == nil) && a.light.configBytes.elementsEqual(b.light.configBytes) && a.dark.configBytes.elementsEqual(b.dark.configBytes)
        }
        if field.input.kind == GHOSTTY_CONFIG_INPUT_KEY_REMAPS { return keyRemaps(field).matches(other.keyRemaps(field)) }
        if field.input.kind == GHOSTTY_CONFIG_INPUT_SOURCES { return inputs(field) == other.inputs(field) }
        if field.input.kind == GHOSTTY_CONFIG_INPUT_BOUNDARIES { return boundaries(field).values.elementsEqual(other.boundaries(field).values) }
        if field.input.kind == GHOSTTY_CONFIG_INPUT_ENV {
            return equalConfigurationEnvironments((config + field.input.offset).load(as: UnsafeMutableRawPointer?.self),
                                                 (other.config + field.input.offset).load(as: UnsafeMutableRawPointer?.self))
        }
        if field.input.kind == GHOSTTY_CONFIG_INPUT_FONT_MAP || field.input.kind == GHOSTTY_CONFIG_INPUT_CLIPBOARD_MAP {
            return mappings(field).elementsEqual(other.mappings(field))
        }
        if field.input.kind == GHOSTTY_CONFIG_INPUT_PATH || field.input.kind == GHOSTTY_CONFIG_INPUT_PATHS {
            return equalConfigurationPaths(paths(field), other.paths(field))
        }
        if field.input.kind == GHOSTTY_CONFIG_INPUT_FONT_AXES {
            return fontAxes(field).elementsEqual(other.fontAxes(field)) { $0.id == $1.id && $0.value == $1.value }
        }
        if field.input.kind == GHOSTTY_CONFIG_INPUT_COMMAND { return command(field).matches(other.command(field)) }
        if field.input.kind == GHOSTTY_CONFIG_INPUT_SCROLL_MULTIPLIER {
            let left = scrollMultiplier(field), right = other.scrollMultiplier(field)
            return left.precision == right.precision && left.discrete == right.discrete
        }
        if field.input.kind == GHOSTTY_CONFIG_INPUT_QUICK_SIZE { return quickSize(field) == other.quickSize(field) }
        let left = atom(field), right = other.atom(field)
        guard left.kind == right.kind, let kind = Kind(rawValue: left.kind) else { return false }
        switch kind {
        case .text:
            guard left.bits == right.bits else { return false }
            return left.bits == 0 || memcmp(left.data!, right.data!, Int(left.bits)) == 0
        case .float32:
            return Float(bitPattern: UInt32(truncatingIfNeeded: left.bits)) == Float(bitPattern: UInt32(truncatingIfNeeded: right.bits))
        case .float64, .metricScale: return Double(bitPattern: left.bits) == Double(bitPattern: right.bits)
        default: return left.bits == right.bits
        }
    }

    /// A root sequence and its chained actions form one group. Named tables follow
    /// the root table without documentation separators, as in the text configuration.
    func writeBindingListing(docs: Bool, write: @escaping (Data) throws -> Void) throws {
        let output = ConfigurationOutput(capacity: 1024, write: write)
        try writeBindings(docs: docs, into: output)
        try output.flush()
    }

    private func writeBindings(docs: Bool, into sink: ConfigurationOutput) throws {
        try NativeBindingSet.read(config).write(docs: docs, into: sink)
    }

    func bindingListing(docs: Bool) -> Data? {
        var output = Data()
        do {
            try writeBindingListing(docs: docs) { output.append($0) }
            return output
        } catch { return nil }
    }

    /// Complete blocks stay visible on stdout if a later value exceeds the parser's limit.
    func writeConfiguration(comparedTo defaults: Self?, docs: [String: String], into output: ConfigurationOutput) throws {
        for field in fields.sorted(by: { $0.order < $1.order }) {
            if let defaults, matches(field, defaults) { continue }
            let name = String(cString: field.key)
            let help = docs[name]
            if let help {
                for line in help.components(separatedBy: "\n") {
                    try output.append("# ".utf8)
                    try output.append(line.utf8)
                    try output.append(CollectionOfOne(10))
                }
            }
            try write(field, name: name, into: output)
            if help != nil { try output.append(CollectionOfOne(10)) }
        }
    }

    func formatted(_ key: String) -> String? {
        guard let field = field(named: key) else { return nil }
        var bytes = Data()
        let output = ConfigurationOutput(capacity: .max) { bytes.append($0) }
        do {
            try write(field, name: key, into: output)
            try output.flush()
            return String(data: bytes, encoding: .utf8) ?? ""
        } catch { return nil }
    }

    private func write(_ field: ghostty_config_field_s, name: String, into output: ConfigurationOutput) throws {
        if name == "keybind" { return try writeBindings(docs: false, into: output) }
        if field.input.kind == GHOSTTY_CONFIG_INPUT_BOUNDARIES { return try output.entry(name, value: boundaries(field).formatted()) }
        if field.input.kind == GHOSTTY_CONFIG_INPUT_LINK { return }
        if field.input.kind == GHOSTTY_CONFIG_INPUT_DIRECTORY { return try output.entry(name, value: (config + field.input.offset).load(as: ghostty_config_directory_s.self).spelling) }
        if field.input.kind == GHOSTTY_CONFIG_INPUT_THEME {
            let names = (config + field.input.offset).load(as: ghostty_config_theme_s.self)
            guard let text = names.spelling else { throw ConfigurationStorage.ParseFailure(name: "WriteFailed") }
            return try output.entry(name, value: text)
        }
        if field.input.kind == GHOSTTY_CONFIG_INPUT_KEY_REMAPS {
            let mappings = keyRemaps(field).rows
            if mappings.isEmpty { return try output.entry(name, value: [UInt8]()) }
            for row in mappings { try output.entry(name, value: row.spelling.utf8) }
            return
        }
        if field.input.kind == GHOSTTY_CONFIG_INPUT_SOURCES {
            let rows = inputs(field)
            if rows.isEmpty { return try output.entry(name, value: [UInt8]()) }
            guard rows.allSatisfy({ $0.spelling.length - 1 + ($0.path ? 5 : 4) <= 4096 }) else { throw ConfigurationStorage.ParseFailure(name: "WriteFailed") }
            for row in rows {
                try output.entry(name, value: Array((row.path ? "path:" : "raw:").utf8) + row.spelledBytes)
            }
            return
        }
        if field.input.kind == GHOSTTY_CONFIG_INPUT_ENV {
            guard let owner = (config + field.input.offset).load(as: UnsafeMutableRawPointer?.self) else { return try output.entry(name, value: [UInt8]()) }
            for item in ConfigurationEnvironment.borrow(owner).entries {
                try output.entry(name, value: Array(item.bytes.key) + [61] + item.bytes.value)
            }
            return
        }
        if field.input.kind == GHOSTTY_CONFIG_INPUT_FONT_MAP || field.input.kind == GHOSTTY_CONFIG_INPUT_CLIPBOARD_MAP {
            let rows = mappings(field)
            if rows.isEmpty { return try output.entry(name, value: [UInt8]()) }
            let values = try rows.map { row in
                try withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 1024) { buffer in
                    let count = row.format(into: buffer)
                    guard count >= 0 else { throw ConfigurationStorage.ParseFailure(name: "WriteFailed") }
                    return Data(buffer.prefix(count))
                }
            }
            for value in values { try output.entry(name, value: value) }
            return
        }
        if field.input.kind == GHOSTTY_CONFIG_INPUT_PATH || field.input.kind == GHOSTTY_CONFIG_INPUT_PATHS {
            guard let owner = paths(field) else { return try output.entry(name, value: [UInt8]()) }
            let entries = ConfigurationPathList.borrow(owner).entries
            guard entries.allSatisfy({ !$0.optional || $0.bytes.count <= Int(PATH_MAX) }) else {
                throw ConfigurationStorage.ParseFailure(name: "WriteFailed")
            }
            for entry in entries {
                if entry.optional { try output.entry(name, value: [63] + entry.bytes) } else { try output.entry(name, value: entry.bytes) }
            }
            return
        }
        if field.input.kind == GHOSTTY_CONFIG_INPUT_FONT_AXES {
            let axes = fontAxes(field)
            if axes.isEmpty { return try output.entry(name, value: [UInt8]()) }
            // Preserve the historical per-entry size limit and publish this field only after validation.
            let entries: [Data] = try axes.map { axis in
                var tag = axis.id.bigEndian
                var bytes = withUnsafeBytes(of: &tag) { Data($0) }
                bytes.append(61)
                bytes.append(contentsOf: Self.decimal(String(axis.value)).utf8)
                guard bytes.count <= 128 else { throw ConfigurationStorage.ParseFailure(name: "WriteFailed") }
                return bytes
            }
            for bytes in entries { try output.entry(name, value: bytes) }
            return
        }
        if field.input.kind == GHOSTTY_CONFIG_INPUT_STRINGS {
            guard let owner = strings(field) else { return try output.entry(name, value: [UInt8]()) }
            for index in 0..<countConfigurationStrings(owner) {
                var count = 0
                let bytes = getConfigurationString(owner, index, &count)
                try output.entry(name, value: UnsafeBufferPointer(start: bytes, count: count))
            }
            return
        }
        if field.input.kind == GHOSTTY_CONFIG_INPUT_COMMAND {
            guard let bytes = command(field).formattedBytes else { throw ConfigurationStorage.ParseFailure(name: "WriteFailed") }
            return try output.entry(name, value: bytes)
        }
        if field.input.kind == GHOSTTY_CONFIG_INPUT_SCROLL_MULTIPLIER {
            let pair = scrollMultiplier(field)
            let text = "precision:" + Self.decimal(String(pair.precision)) + ",discrete:" + Self.decimal(String(pair.discrete))
            return try output.entry(name, value: text.utf8)
        }
        if field.input.kind == GHOSTTY_CONFIG_INPUT_QUICK_SIZE {
            let size = quickSize(field)
            guard let primary = size.primary else { return }
            func axis(_ size: QuickTerminalSize.Size) -> String {
                switch size {
                case .percentage(let percent): Self.decimal(String(percent)) + "%"
                case .pixels(let pixels): String(pixels) + "px"
                }
            }
            let text = axis(primary) + (size.secondary.map { "," + axis($0) } ?? "")
            return try output.entry(name, value: text.utf8)
        }
        let atom = atom(field)
        guard let kind = Kind(rawValue: atom.kind) else { throw ConfigurationStorage.ParseFailure(name: "WriteFailed") }
        let value: String
        switch kind {
        case .empty: value = ""
        case .boolean: value = atom.bits == 0 ? "false" : "true"
        case .signed: value = String(Int64(bitPattern: atom.bits))
        case .unsigned: value = String(atom.bits)
        case .limit: value = atom.bits == UInt64.max >> (64 - Int(field.input.width)) ? "unlimited" : String(atom.bits)
        case .blur: value = WindowBackgroundBlur(rawValue: Int16(truncatingIfNeeded: atom.bits)).text
        case .float32: value = Self.decimal(String(Float(bitPattern: UInt32(truncatingIfNeeded: atom.bits))))
        case .float64: value = Self.decimal(String(Double(bitPattern: atom.bits)))
        case .metricScale: value = Self.decimal(String((Double(bitPattern: atom.bits) - 1) * 100)) + "%"
        case .text:
            let bytes = UnsafeBufferPointer(start: atom.data, count: Int(atom.bits))
            return try output.entry(name, value: bytes)
        case .flags:
            value = ConfigurationSchema.choices(field.input).enumerated().map { bit, bytes in
                let flag = String(validating: bytes, as: UTF8.self)!
                return (atom.bits & (1 << bit) == 0 ? "no-" : "") + flag
            }.joined(separator: ",")
        case .color:
            let rgb = String(atom.bits, radix: 16)
            value = "#" + String(repeating: "0", count: 6 - rgb.count) + rgb
        case .duration: value = ConfigurationDuration.format(atom.bits)
        case .padding: value = WindowAppearance.paddingText(UInt32(truncatingIfNeeded: atom.bits), UInt32(atom.bits >> 32))
        }
        try output.entry(name, value: value.utf8)
    }

    // The CLI prints the shortest round-trip decimal without exponent notation.
    static func decimal(_ text: String) -> String {
        guard let marker = text.firstIndex(of: "e"), let power = Int(text[text.index(after: marker)...]) else {
            return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
        }
        var mantissa = String(text[..<marker])
        let sign = mantissa.first == "-" ? "-" : ""
        if !sign.isEmpty { mantissa.removeFirst() }
        let parts = mantissa.split(separator: ".")
        let digits = parts.joined()
        let point = parts[0].count + power
        if point <= 0 { return sign + "0." + String(repeating: "0", count: -point) + digits }
        if point >= digits.count { return sign + digits + String(repeating: "0", count: point - digits.count) }
        return sign + digits.prefix(point) + "." + digits.dropFirst(point)
    }
}
