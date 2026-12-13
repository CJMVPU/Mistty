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
    private func text(_ key: String) -> String? {
        let value = atom(key)
        return value.kind == .text ? configurationString(value.data) : nil
    }
    private func optionalColor(_ key: String) -> OptionalColor {
        let value = atom(key)
        let color = ConfigColor(r: UInt8(truncatingIfNeeded: value.bits >> 16), g: UInt8(truncatingIfNeeded: value.bits >> 8),
                                          b: UInt8(truncatingIfNeeded: value.bits))
        return .init(value: color, present: value.kind != .empty)
    }
    private func position(_ key: String) -> OptionalPosition {
        let value = atom(key)
        return .init(value: Int16(truncatingIfNeeded: value.bits), present: value.kind != .empty)
    }
    private func milliseconds(_ key: String) -> UInt { UInt(min(UInt64(UInt32.max), bits(key) / 1_000_000)) }
    private func path(_ key: String) -> ConfigPathRecord {
        guard let path = config.paths[field(key).order]?.entries.first else { return .init() }
        return .init(path: configurationString(path.bytes), optional: path.optional)
    }

    func read() -> ConfigView {
        var view = ConfigView()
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
        view.quick_terminal_size = config.quickSize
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
        view.window_decoration = WindowDecoration(rawValue: UInt32(config["window-decoration"])) ?? .auto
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

nonisolated struct ConfigStorage {
    var metadata: ConfigMetadata = .init()
    var session: SessionDefaults = .init()
    var selection = SessionSelectionPolicy()
    var display: ConfigView = .init()
    var fontPlan: FontGridPlan?
    var font_points: Float = 0
}

nonisolated struct ConfigPathRecord {
    var path: String?
    var optional: Bool = false
}

nonisolated struct OptionalPosition {
    var value: Int16 = 0
    var present: Bool = false
}

nonisolated struct OptionalColor {
    var value: ConfigColor = .init()
    var present: Bool = false
}

nonisolated struct ConfigView {
    var abnormal_command_exit_runtime: UInt32 = 0
    var background: ConfigColor = .init()
    var background_blur: Int16 = 0
    var background_opacity: Double = 0
    var bell_audio_path: ConfigPathRecord = .init()
    var bell_audio_volume: Double = 0
    var bell_features: UInt32 = 0
    var drag_handle: String?
    var focus_follows_mouse: Bool = false
    var initial_window: Bool = false
    var macos_applescript: Bool = false
    var macos_auto_secure_input: Bool = false
    var macos_dock_drop_behavior: String?
    var macos_hidden: String?
    var macos_secure_input_indication: Bool = false
    var macos_shortcuts: String?
    var macos_titlebar_proxy_icon: String?
    var macos_titlebar_style: String?
    var macos_window_buttons: String?
    var macos_window_shadow: Bool = false
    var maximize: Bool = false
    var notify_on_command_finish: String?
    var notify_on_command_finish_action: UInt32 = 0
    var notify_on_command_finish_after: UInt = 0
    var progress_style: Bool = false
    var quick_terminal_animation_duration: Double = 0
    var quick_terminal_autohide: Bool = false
    var quick_terminal_position: String?
    var quick_terminal_screen: String?
    var quick_terminal_size = QuickTerminalSize()
    var quick_terminal_space_behavior: String?
    var quit_after_last_window_closed: Bool = false
    var resize_overlay: String?
    var resize_overlay_duration: UInt = 0
    var resize_overlay_position: String?
    var scrollbar: String?
    var split_divider_color: OptionalColor = .init()
    var split_preserve_zoom: UInt32 = 0
    var title: String?
    var undo_timeout: UInt = 0
    var unfocused_split_fill: OptionalColor = .init()
    var unfocused_split_opacity: Double = 0
    var window_decoration = WindowDecoration.auto
    var window_new_tab_position: String?
    var window_position_x: OptionalPosition = .init()
    var window_position_y: OptionalPosition = .init()
    var window_save_state: String?
    var window_step_resize: Bool = false
    var inherit_font_size: Bool = false
    var inherit_window_directory: Bool = false
    var inherit_tab_directory: Bool = false
    var inherit_split_directory: Bool = false
    var window_theme: String?
    var window_title_font_family: String?
}
