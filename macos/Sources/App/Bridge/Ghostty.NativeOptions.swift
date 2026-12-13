import Darwin
import GhosttyKit

/// Immutable after startup. Each generation copies the default slots and
/// replaces only its own references. Static strings can be borrowed directly.
nonisolated final class NativeOptions: @unchecked Sendable {
    static let shared = NativeOptions()
    let layout: ghostty_option_layout_s
    let catalog: ghostty_option_catalog_s

    struct Field {
        let name: StaticString
        let input: ghostty_config_field_input_s

        init(_ name: StaticString, _ kind: ghostty_config_field_kind_e, bytes: UInt8 = 0, width: UInt8 = 0,
             first: Int32 = 0, mask: UInt64 = 0, bits: UInt64 = 0, tagged: Bool = false, suggest: Bool = false,
             choices: StaticString? = nil, text: StaticString? = nil) {
            self.name = name
            input = .init(offset: 0, choices: choices.map { UnsafeRawPointer($0.utf8Start).assumingMemoryBound(to: CChar.self) },
                          choices_len: choices?.utf8CodeUnitCount ?? 0, kind: kind, enum_first: first, width: width,
                          scalar_bytes: bytes, suggest_choices: suggest, tagged_scalar: tagged, flag_defaults: mask,
                          default_text: .init(bytes: text?.utf8Start, count: text?.utf8CodeUnitCount ?? 0), default_bits: bits)
        }

        var storageSize: Int {
            if input.scalar_bytes > 0 { return Int(input.scalar_bytes) }
            switch input.kind {
            case GHOSTTY_CONFIG_INPUT_TEXT: return MemoryLayout<ghostty_launch_arg_s>.stride
            case GHOSTTY_CONFIG_INPUT_STRINGS: return MemoryLayout<ghostty_config_strings_s>.stride
            case GHOSTTY_CONFIG_INPUT_FONT_METRIC: return MemoryLayout<ghostty_config_metric_s>.stride
            case GHOSTTY_CONFIG_INPUT_QUICK_SIZE: return MemoryLayout<ghostty_config_quick_terminal_size_s>.stride
            case GHOSTTY_CONFIG_INPUT_FONT_AXES: return MemoryLayout<ghostty_config_axes_s>.stride
            case GHOSTTY_CONFIG_INPUT_SCROLL_MULTIPLIER: return MemoryLayout<ghostty_scroll_multiplier_s>.stride
            case GHOSTTY_CONFIG_INPUT_COMMAND: return MemoryLayout<ghostty_launch_command_s>.stride
            case GHOSTTY_CONFIG_INPUT_PATH, GHOSTTY_CONFIG_INPUT_PATHS: return MemoryLayout<ghostty_config_paths_s>.stride
            case GHOSTTY_CONFIG_INPUT_FONT_MAP, GHOSTTY_CONFIG_INPUT_CLIPBOARD_MAP: return MemoryLayout<ghostty_config_mappings_s>.stride
            case GHOSTTY_CONFIG_INPUT_ENV: return MemoryLayout<UnsafeRawPointer?>.stride
            case GHOSTTY_CONFIG_INPUT_SOURCES: return MemoryLayout<ghostty_config_sources_field_s>.stride
            case GHOSTTY_CONFIG_INPUT_BOUNDARIES: return MemoryLayout<ghostty_config_boundaries_s>.stride
            case GHOSTTY_CONFIG_INPUT_KEY_REMAPS: return MemoryLayout<ghostty_config_key_remaps_s>.stride
            case GHOSTTY_CONFIG_INPUT_DIRECTORY: return MemoryLayout<ghostty_config_directory_s>.stride
            case GHOSTTY_CONFIG_INPUT_THEME: return MemoryLayout<ghostty_config_theme_s>.stride
            case GHOSTTY_CONFIG_INPUT_LINK: return MemoryLayout<Bool>.stride
            case GHOSTTY_CONFIG_INPUT_BINDINGS: return MemoryLayout<NativeBindingSet.Handle>.stride
            default: preconditionFailure("Missing option storage for \(name)")
            }
        }
    }

    private static func initialize(_ input: ghostty_config_field_input_s, at slot: UnsafeMutableRawPointer) {
        if input.scalar_bytes > 0 {
            withUnsafeBytes(of: input.default_bits) { slot.copyMemory(from: $0.baseAddress!, byteCount: Int(input.scalar_bytes)) }
            return
        }
        switch input.kind {
        case GHOSTTY_CONFIG_INPUT_TEXT:
            slot.storeBytes(of: input.default_text, as: ghostty_launch_arg_s.self)
        case GHOSTTY_CONFIG_INPUT_SCROLL_MULTIPLIER:
            slot.storeBytes(of: ghostty_scroll_multiplier_s(precision: 1, discrete: 3), as: ghostty_scroll_multiplier_s.self)
        case GHOSTTY_CONFIG_INPUT_LINK:
            slot.storeBytes(of: true, as: Bool.self)
        case GHOSTTY_CONFIG_INPUT_BOUNDARIES:
            let points = "\0 \t'\"│`|:;,()[]{}<>$，。；：！？、（）【】「」『』《》〈〉“”‘’　".unicodeScalars.map(\.value)
            let buffer = UnsafeMutablePointer<UInt32>.allocate(capacity: points.count)
            buffer.initialize(from: points, count: points.count)
            let value = ghostty_config_boundaries_s(points: nil, count: 0, defaults: UnsafePointer(buffer), default_count: points.count)
            slot.storeBytes(of: value, as: ghostty_config_boundaries_s.self)
        default: break
        }
    }

    private init() {
        var layout = ghostty_option_layout_s()
        layout.alignment = MemoryLayout<UInt64>.alignment
        let word = MemoryLayout<UnsafeRawPointer>.stride
        var count = 0
        func reserve(_ size: Int) -> Int {
            let start = count
            count += (size + word - 1) & ~(word - 1)
            return start
        }
        layout.native_arena = reserve(word)
        layout.diagnostics = reserve(MemoryLayout<ghostty_config_diagnostics_s>.stride)
        layout.sources = reserve(word)
        layout.replay = reserve(word)
        layout.appearance = reserve(1)
        layout.font_plan = reserve(word)
        layout.theme_dependent = reserve(1)
        layout.palette_len = 256 * MemoryLayout<UInt32>.stride + 4 * MemoryLayout<UInt64>.stride
        layout.palette = reserve(layout.palette_len)
        layout.palette_value = layout.palette
        layout.palette_mask = layout.palette + 256 * MemoryLayout<UInt32>.stride
        var fields = [ghostty_config_field_s]()
        for (order, field) in Self.definitions.enumerated() {
            var input = field.input
            input.offset = reserve(field.storageSize)
            let name = UnsafeRawPointer(field.name.utf8Start).assumingMemoryBound(to: CChar.self)
            fields.append(.init(input: input, order: order, key: name))
        }
        fields.sort { strcmp($0.key, $1.key) < 0 }
        let descriptors = UnsafeMutablePointer<ghostty_config_field_s>.allocate(capacity: fields.count)
        descriptors.initialize(from: fields, count: fields.count)
        let memory = calloc(1, count)!
        let colors = TerminalGridResources.shared.builtIn
        (memory + layout.palette_value).copyMemory(from: colors, byteCount: 256 * MemoryLayout<UInt32>.stride)
        for field in fields { Self.initialize(field.input, at: memory + field.input.offset) }
        layout.size = count
        layout.defaults = UnsafeRawPointer(memory)
        self.layout = layout
        let fonts = UnsafeMutablePointer<ghostty_font_resources_s>.allocate(capacity: 1)
        fonts.initialize(to: RenderResources.fonts())
        catalog = .init(fields: UnsafePointer(descriptors), count: fields.count, fonts: UnsafePointer(fonts),
                        default_palette: colors)
    }
}
