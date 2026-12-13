import Darwin

nonisolated struct OptionLayout {
    var defaults: UnsafeRawPointer! = nil
    var size: Int = 0
    var alignment: Int = 0
    var diagnostics: Int = 0
    var palette: Int = 0
    var palette_len: Int = 0
    var palette_value: Int = 0
    var palette_mask: Int = 0
}

/// Immutable scalar defaults. Swift reference fields live on OptionGeneration.
nonisolated final class NativeOptions: @unchecked Sendable {
    static let shared = NativeOptions()
    let layout: OptionLayout
    let catalog: OptionCatalog
    let ownedFields: [ConfigField]

    struct Field {
        let name: StaticString
        let input: ConfigFieldInput

        init(_ name: StaticString, _ kind: ConfigFieldKind, bytes: UInt8 = 0, width: UInt8 = 0,
             first: Int32 = 0, mask: UInt64 = 0, bits: UInt64 = 0, tagged: Bool = false, suggest: Bool = false,
             choices: StaticString? = nil, text: StaticString? = nil) {
            self.name = name
            input = .init(choices: choices.map { UnsafeRawPointer($0.utf8Start).assumingMemoryBound(to: CChar.self) },
                          choices_len: choices?.utf8CodeUnitCount ?? 0, kind: kind, enum_first: first, width: width,
                          scalar_bytes: bytes, suggest_choices: suggest, tagged_scalar: tagged, flag_defaults: mask,
                          default_text: .init(bytes: text?.utf8Start, count: text?.utf8CodeUnitCount ?? 0), default_bits: bits)
        }

        var storageSize: Int {
            if input.scalar_bytes > 0 { return Int(input.scalar_bytes) }
            switch input.kind {
            case .strings, .path, .paths, .fontMap, .clipboardMap, .env, .sources, .bindings, .boundaries, .fontAxes:
                return 0 // Swift-owned fields use their schema order, never a byte offset.
            case ConfigFieldKind.text: return MemoryLayout<LaunchArg>.stride
            case ConfigFieldKind.fontMetric: return MemoryLayout<ConfigMetric>.stride
            case ConfigFieldKind.quickSize: return MemoryLayout<ConfigQuickTerminalSize>.stride
            case ConfigFieldKind.scrollMultiplier: return MemoryLayout<ScrollMultiplier>.stride
            case ConfigFieldKind.command: return MemoryLayout<LaunchCommand>.stride
            case ConfigFieldKind.keyRemaps: return MemoryLayout<ConfigKeyRemaps>.stride
            case ConfigFieldKind.directory: return MemoryLayout<ConfigDirectory>.stride
            case ConfigFieldKind.theme: return MemoryLayout<ConfigTheme>.stride
            case ConfigFieldKind.link: return MemoryLayout<Bool>.stride
            default: preconditionFailure("Missing option storage for \(name)")
            }
        }
    }

    private static func initialize(_ input: ConfigFieldInput, at slot: UnsafeMutableRawPointer) {
        if input.scalar_bytes > 0 {
            withUnsafeBytes(of: input.default_bits) { slot.copyMemory(from: $0.baseAddress!, byteCount: Int(input.scalar_bytes)) }
            return
        }
        switch input.kind {
        case ConfigFieldKind.text:
            slot.storeBytes(of: input.default_text, as: LaunchArg.self)
        case ConfigFieldKind.scrollMultiplier:
            slot.storeBytes(of: ScrollMultiplier(precision: 1, discrete: 3), as: ScrollMultiplier.self)
        case ConfigFieldKind.link:
            slot.storeBytes(of: true, as: Bool.self)
        default: break
        }
    }

    private init() {
        var layout = OptionLayout()
        layout.alignment = MemoryLayout<UInt64>.alignment
        let word = MemoryLayout<UnsafeRawPointer>.stride
        var count = 0
        func reserve(_ size: Int) -> Int {
            let start = count
            count += (size + word - 1) & ~(word - 1)
            return start
        }
        layout.diagnostics = reserve(MemoryLayout<ConfigDiagnostics>.stride)
        layout.palette_len = 256 * MemoryLayout<UInt32>.stride + 4 * MemoryLayout<UInt64>.stride
        layout.palette = reserve(layout.palette_len)
        layout.palette_value = layout.palette
        layout.palette_mask = layout.palette + 256 * MemoryLayout<UInt32>.stride
        var fields = [ConfigField]()
        for (order, field) in Self.definitions.enumerated() {
            var input = field.input
            let size = field.storageSize
            input.byteOffset = size == 0 ? nil : reserve(size)
            let name = UnsafeRawPointer(field.name.utf8Start).assumingMemoryBound(to: CChar.self)
            fields.append(.init(input: input, order: order, key: name))
        }
        fields.sort { strcmp($0.key, $1.key) < 0 }
        ownedFields = fields.filter { [.command, .directory, .theme].contains($0.input.kind) }
        let descriptors = UnsafeMutablePointer<ConfigField>.allocate(capacity: fields.count)
        descriptors.initialize(from: fields, count: fields.count)
        let memory = calloc(1, count)!
        let colors = TerminalGridResources.shared.builtIn
        (memory + layout.palette_value).copyMemory(from: colors, byteCount: 256 * MemoryLayout<UInt32>.stride)
        for field in fields where field.input.byteOffset != nil { Self.initialize(field.input, at: memory + field.input.offset) }
        layout.size = count
        layout.defaults = UnsafeRawPointer(memory)
        self.layout = layout
        let fonts = UnsafeMutablePointer<FontResourcesRecord>.allocate(capacity: 1)
        fonts.initialize(to: RenderResources.fonts())
        catalog = .init(fields: UnsafePointer(descriptors), count: fields.count, fonts: UnsafePointer(fonts),
                        default_palette: colors)
    }
}
