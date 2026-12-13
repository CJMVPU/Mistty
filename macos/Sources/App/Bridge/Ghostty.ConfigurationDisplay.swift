import Darwin
import GhosttyKit

nonisolated enum ConfigurationAtomKind: UInt8 { case empty, boolean, signed, unsigned, float32, float64, text, flags, color, duration, padding = 11, limit, blur, metricScale }

nonisolated extension ConfigurationSchema {
    static func atom(_ field: ghostty_config_field_s, in config: ghostty_config_t) -> ghostty_config_atom_s {
        let input = field.input
        if input.kind == GHOSTTY_CONFIG_INPUT_TEXT {
            let text = (config + input.offset).load(as: ghostty_launch_arg_s.self)
            if text.bytes == nil { return .init(data: nil, bits: 0, kind: ConfigurationAtomKind.empty.rawValue) }
            return .init(data: text.bytes, bits: UInt64(text.count), kind: ConfigurationAtomKind.text.rawValue)
        }
        if input.kind == GHOSTTY_CONFIG_INPUT_FONT_METRIC {
            let metric = config.advanced(by: input.offset).assumingMemoryBound(to: ghostty_config_metric_s.self).pointee
            switch metric.kind {
            case GHOSTTY_METRIC_PIXELS: return .init(data: nil, bits: UInt64(bitPattern: Int64(metric.value)), kind: ConfigurationAtomKind.signed.rawValue)
            case GHOSTTY_METRIC_SCALE: return .init(data: nil, bits: metric.value.bitPattern, kind: ConfigurationAtomKind.metricScale.rawValue)
            default: return .init(data: nil, bits: 0, kind: ConfigurationAtomKind.empty.rawValue)
            }
        }
        precondition(input.scalar_bytes != 0)
        var bits: UInt64 = 0
        withUnsafeMutableBytes(of: &bits) {
            $0.baseAddress!.copyMemory(from: config.advanced(by: input.offset), byteCount: Int(input.scalar_bytes))
        }
        if input.tagged_scalar {
            if bits == UInt32.max { return .init(data: nil, bits: 0, kind: ConfigurationAtomKind.empty.rawValue) }
            switch input.kind {
            case GHOSTTY_CONFIG_INPUT_CELL_COLOR, GHOSTTY_CONFIG_INPUT_BOLD_COLOR, GHOSTTY_CONFIG_INPUT_RGB:
                let name: StaticString
                switch bits >> 24 {
                case 0: return .init(data: nil, bits: bits, kind: ConfigurationAtomKind.color.rawValue)
                case 1: name = "cell-foreground"
                case 2: name = "cell-background"
                case 3: name = "bright"
                default: preconditionFailure("Invalid stored color tag")
                }
                return .init(data: name.utf8Start, bits: UInt64(name.utf8CodeUnitCount), kind: ConfigurationAtomKind.text.rawValue)
            default: break
            }
        }
        let kind: ConfigurationAtomKind
        switch input.kind {
        case GHOSTTY_CONFIG_INPUT_LIMIT: kind = .limit
        case GHOSTTY_CONFIG_INPUT_BLUR: kind = .blur
        case GHOSTTY_CONFIG_INPUT_RGB:
            kind = .color
            bits = UInt64(UInt32(truncatingIfNeeded: bits).byteSwapped >> 8)
        case GHOSTTY_CONFIG_INPUT_DURATION: kind = .duration
        case GHOSTTY_CONFIG_INPUT_PADDING: kind = .padding
        case GHOSTTY_CONFIG_INPUT_FLAGS:
            kind = .flags
            bits &= UInt64.max >> (64 - Int(input.width))
        case GHOSTTY_CONFIG_INPUT_BOOL: kind = .boolean
        case GHOSTTY_CONFIG_INPUT_SIGNED:
            kind = .signed
            let shift = 64 - Int(input.width)
            bits = UInt64(bitPattern: Int64(bitPattern: bits << shift) >> shift)
        case GHOSTTY_CONFIG_INPUT_UNSIGNED: kind = .unsigned
        case GHOSTTY_CONFIG_INPUT_FLOAT32: kind = .float32
        case GHOSTTY_CONFIG_INPUT_FLOAT64: kind = .float64
        case GHOSTTY_CONFIG_INPUT_ENUM, GHOSTTY_CONFIG_INPUT_DECORATION:
            var name = input.choices!
            let mask = UInt64.max >> (64 - 8 * Int(input.scalar_bytes))
            let index = (bits &- UInt64(bitPattern: Int64(input.enum_first))) & mask
            for _ in 0..<index { name += strlen(name) + 1 }
            return .init(data: UnsafeRawPointer(name).assumingMemoryBound(to: UInt8.self), bits: UInt64(strlen(name)), kind: ConfigurationAtomKind.text.rawValue)
        default: preconditionFailure("Unsupported scalar configuration field")
        }
        return .init(data: nil, bits: bits, kind: kind.rawValue)
    }
}

/// Borrows field values from an immutable generation while constructing the App display snapshot.
nonisolated struct ConfigurationDisplay {
    let config: ghostty_config_t
    let fields: UnsafeBufferPointer<ghostty_config_field_s>

    func field(_ name: StaticString) -> ghostty_config_field_s {
        ConfigurationSchema.field(.init(start: name.utf8Start, count: name.utf8CodeUnitCount), in: fields)!
    }

    func atom(_ key: StaticString) -> ghostty_config_atom_s { ConfigurationSchema.atom(field(key), in: config) }
    func bits(_ key: StaticString) -> UInt64 { atom(key).bits }
    private func text(_ key: StaticString) -> UnsafePointer<CChar>? {
        atom(key).data.map { UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self) }
    }
    private func optionalColor(_ key: StaticString) -> ghostty_optional_color_s {
        let value = atom(key)
        let color = ghostty_config_color_s(r: UInt8(truncatingIfNeeded: value.bits >> 16), g: UInt8(truncatingIfNeeded: value.bits >> 8),
                                          b: UInt8(truncatingIfNeeded: value.bits))
        return .init(value: color, present: value.kind != ConfigurationAtomKind.empty.rawValue)
    }
    private func position(_ key: StaticString) -> ghostty_optional_position_s {
        let value = atom(key)
        return .init(value: Int16(truncatingIfNeeded: value.bits), present: value.kind != ConfigurationAtomKind.empty.rawValue)
    }
    private func milliseconds(_ key: StaticString) -> UInt { UInt(min(UInt64(UInt32.max), bits(key) / 1_000_000)) }
    private func path(_ key: StaticString) -> ghostty_config_path_s {
        let slot = (config + field(key).input.offset).assumingMemoryBound(to: ghostty_config_paths_s.self)
        var path = ghostty_config_path_entry_s()
        guard let owner = slot.pointee.owner, getConfigurationPath(owner, 0, &path) else { return .init() }
        return .init(path: UnsafeRawPointer(path.bytes).assumingMemoryBound(to: CChar.self), optional: path.optional)
    }

    func read() -> ghostty_config_view_s {
        var view = ghostty_config_view_s()
        view.abnormal_command_exit_runtime = UInt32(bits("abnormal-command-exit-runtime"))
        view.background = optionalColor("background").value
        view.background_blur = Int16(truncatingIfNeeded: bits("background-blur"))
        view.background_opacity = Double(bitPattern: bits("background-opacity"))
        view.bell_audio_path = path("bell-audio-path")
        view.bell_audio_volume = Double(bitPattern: bits("bell-audio-volume"))
        view.bell_features = UInt32(bits("bell-features"))
        view.drag_handle = text("drag-handle")
        view.focus_follows_mouse = bits("focus-follows-mouse") != 0
        view.initial_window = bits("initial-window") != 0
        view.macos_applescript = bits("macos-applescript") != 0
        view.macos_auto_secure_input = bits("macos-auto-secure-input") != 0
        view.macos_dock_drop_behavior = text("macos-dock-drop-behavior")
        view.macos_hidden = text("macos-hidden")
        view.macos_secure_input_indication = bits("macos-secure-input-indication") != 0
        view.macos_shortcuts = text("macos-shortcuts")
        view.macos_titlebar_proxy_icon = text("macos-titlebar-proxy-icon")
        view.macos_titlebar_style = text("macos-titlebar-style")
        view.macos_window_buttons = text("macos-window-buttons")
        view.macos_window_shadow = bits("macos-window-shadow") != 0
        view.maximize = bits("maximize") != 0
        view.notify_on_command_finish = text("notify-on-command-finish")
        view.notify_on_command_finish_action = UInt32(bits("notify-on-command-finish-action"))
        view.notify_on_command_finish_after = milliseconds("notify-on-command-finish-after")
        view.progress_style = bits("progress-style") != 0
        view.quick_terminal_animation_duration = Double(bitPattern: bits("quick-terminal-animation-duration"))
        view.quick_terminal_autohide = bits("quick-terminal-autohide") != 0
        view.quick_terminal_position = text("quick-terminal-position")
        view.quick_terminal_screen = text("quick-terminal-screen")
        view.quick_terminal_size = (config + field("quick-terminal-size").input.offset).load(as: ghostty_config_quick_terminal_size_s.self)
        view.quick_terminal_space_behavior = text("quick-terminal-space-behavior")
        view.quit_after_last_window_closed = bits("quit-after-last-window-closed") != 0
        view.resize_overlay = text("resize-overlay")
        view.resize_overlay_duration = milliseconds("resize-overlay-duration")
        view.resize_overlay_position = text("resize-overlay-position")
        view.scrollbar = text("scrollbar")
        view.split_divider_color = optionalColor("split-divider-color")
        view.split_preserve_zoom = UInt32(bits("split-preserve-zoom"))
        view.title = text("title")
        view.undo_timeout = milliseconds("undo-timeout")
        view.unfocused_split_fill = optionalColor("unfocused-split-fill")
        view.unfocused_split_opacity = Double(bitPattern: bits("unfocused-split-opacity"))
        view.window_decoration = (config + field("window-decoration").input.offset).load(as: ghostty_window_decoration_e.self)
        view.window_new_tab_position = text("window-new-tab-position")
        view.window_position_x = position("window-position-x")
        view.window_position_y = position("window-position-y")
        view.window_save_state = text("window-save-state")
        view.window_step_resize = bits("window-step-resize") != 0
        view.inherit_font_size = bits("window-inherit-font-size") != 0
        view.inherit_window_directory = bits("window-inherit-working-directory") != 0
        view.inherit_tab_directory = bits("tab-inherit-working-directory") != 0
        view.inherit_split_directory = bits("split-inherit-working-directory") != 0
        view.window_theme = text("window-theme")
        view.window_title_font_family = text("window-title-font-family")
        return view
    }
}
