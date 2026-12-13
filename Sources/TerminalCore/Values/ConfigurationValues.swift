nonisolated public struct ReplayKind: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    init(_ value: UInt8 = 0) { rawValue = value }

    static let argument = Self(0)
    static let command = Self(1)
    static let directory = Self(2)
    static let warning = Self(3)
    static let palette = Self(4)
}

nonisolated public struct QuickTerminalSizeTag: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    init(_ value: UInt32 = 0) { rawValue = value }

    static let `none` = Self(0)
    static let percentage = Self(1)
    static let pixels = Self(2)
}

nonisolated public struct WindowDecoration: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    init(_ value: UInt32 = 0) { rawValue = value }

    static let auto = Self(0)
    static let client = Self(1)
    static let server = Self(2)
    static let `none` = Self(3)
}

nonisolated public struct ConfigFullscreen: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    init(_ value: UInt32 = 0) { rawValue = value }

    static let `false` = Self(0)
    static let `true` = Self(1)
    static let nonNative = Self(2)
    static let nonNativeVisibleMenu = Self(3)
    static let nonNativePaddedNotch = Self(4)
}

nonisolated public struct ConfigFieldKind: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    init(_ value: UInt8 = 0) { rawValue = value }

    static let bool = Self(1)
    static let signed = Self(2)
    static let unsigned = Self(3)
    static let float32 = Self(4)
    static let float64 = Self(5)
    static let `enum` = Self(6)
    static let text = Self(7)
    static let strings = Self(8)
    static let flags = Self(9)
    static let rgb = Self(10)
    static let cellColor = Self(11)
    static let boldColor = Self(12)
    static let duration = Self(13)
    static let padding = Self(14)
    static let fontMetric = Self(15)
    static let limit = Self(16)
    static let blur = Self(17)
    static let decoration = Self(18)
    static let quickSize = Self(19)
    static let fontAxes = Self(20)
    static let scrollMultiplier = Self(21)
    static let command = Self(22)
    static let path = Self(23)
    static let paths = Self(24)
    static let fontMap = Self(25)
    static let clipboardMap = Self(26)
    static let env = Self(27)
    static let sources = Self(28)
    static let boundaries = Self(29)
    static let keyRemaps = Self(30)
    static let directory = Self(31)
    static let theme = Self(32)
    static let link = Self(33)
    static let bindings = Self(34)
}

nonisolated public struct ConfigMetricKind: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    init(_ value: UInt8 = 0) { rawValue = value }

    static let unset = Self(0)
    static let pixels = Self(1)
    static let scale = Self(2)
}

nonisolated public struct ConfigDiagnostics {
    var entries: UnsafeMutablePointer<DiagnosticRecord>! = nil
    var count: Int = 0
    var capacity: Int = 0
}

nonisolated public struct ConfigKeyRemaps {
    var sources: InlineArray<8, UInt16> = .init(repeating: 0)
    var targets: InlineArray<8, UInt16> = .init(repeating: 0)
    var count: Int = 0
}

nonisolated public struct ConfigInput {
    var bytes: UnsafePointer<UInt8>! = nil
    var count: Int = 0
    var path: Bool = false
    var spelling: UnsafePointer<CChar>! = nil
    var spelling_len: Int = 0
}

nonisolated public struct ConfigColor {
    var r: UInt8 = 0
    var g: UInt8 = 0
    var b: UInt8 = 0
}

nonisolated public struct ConfigPathRecord {
    var path: UnsafePointer<CChar>! = nil
    var optional: Bool = false
}

nonisolated public struct QuickTerminalDimension {
    private enum Value {
        case empty
        case percentage(Float)
        case pixels(UInt32)
    }
    private var value: Value = .empty
    init() {}

    init(percentage: Float) { value = .percentage(percentage) }
    var percentage: Float {
        get { if case let .percentage(item) = value { return item }; return 0 }
        set { value = .percentage(newValue) }
    }

    init(pixels: UInt32) { value = .pixels(pixels) }
    var pixels: UInt32 {
        get { if case let .pixels(item) = value { return item }; return 0 }
        set { value = .pixels(newValue) }
    }
}

nonisolated public struct QuickTerminalSizeRecord {
    var tag: QuickTerminalSizeTag = .init()
    var value: QuickTerminalDimension = .init()
}

nonisolated public struct ConfigQuickTerminalSize {
    var primary: QuickTerminalSizeRecord = .init()
    var secondary: QuickTerminalSizeRecord = .init()
}

nonisolated public struct OptionalPosition {
    var value: Int16 = 0
    var present: Bool = false
}

nonisolated public struct OptionalColor {
    var value: ConfigColor = .init()
    var present: Bool = false
}

nonisolated public struct ConfigView {
    var abnormal_command_exit_runtime: UInt32 = 0
    var background: ConfigColor = .init()
    var background_blur: Int16 = 0
    var background_opacity: Double = 0
    var bell_audio_path: ConfigPathRecord = .init()
    var bell_audio_volume: Double = 0
    var bell_features: UInt32 = 0
    var drag_handle: UnsafePointer<CChar>! = nil
    var focus_follows_mouse: Bool = false
    var initial_window: Bool = false
    var macos_applescript: Bool = false
    var macos_auto_secure_input: Bool = false
    var macos_dock_drop_behavior: UnsafePointer<CChar>! = nil
    var macos_hidden: UnsafePointer<CChar>! = nil
    var macos_secure_input_indication: Bool = false
    var macos_shortcuts: UnsafePointer<CChar>! = nil
    var macos_titlebar_proxy_icon: UnsafePointer<CChar>! = nil
    var macos_titlebar_style: UnsafePointer<CChar>! = nil
    var macos_window_buttons: UnsafePointer<CChar>! = nil
    var macos_window_shadow: Bool = false
    var maximize: Bool = false
    var notify_on_command_finish: UnsafePointer<CChar>! = nil
    var notify_on_command_finish_action: UInt32 = 0
    var notify_on_command_finish_after: UInt = 0
    var progress_style: Bool = false
    var quick_terminal_animation_duration: Double = 0
    var quick_terminal_autohide: Bool = false
    var quick_terminal_position: UnsafePointer<CChar>! = nil
    var quick_terminal_screen: UnsafePointer<CChar>! = nil
    var quick_terminal_size: ConfigQuickTerminalSize = .init()
    var quick_terminal_space_behavior: UnsafePointer<CChar>! = nil
    var quit_after_last_window_closed: Bool = false
    var resize_overlay: UnsafePointer<CChar>! = nil
    var resize_overlay_duration: UInt = 0
    var resize_overlay_position: UnsafePointer<CChar>! = nil
    var scrollbar: UnsafePointer<CChar>! = nil
    var split_divider_color: OptionalColor = .init()
    var split_preserve_zoom: UInt32 = 0
    var title: UnsafePointer<CChar>! = nil
    var undo_timeout: UInt = 0
    var unfocused_split_fill: OptionalColor = .init()
    var unfocused_split_opacity: Double = 0
    var window_decoration: WindowDecoration = .init()
    var window_new_tab_position: UnsafePointer<CChar>! = nil
    var window_position_x: OptionalPosition = .init()
    var window_position_y: OptionalPosition = .init()
    var window_save_state: UnsafePointer<CChar>! = nil
    var window_step_resize: Bool = false
    var inherit_font_size: Bool = false
    var inherit_window_directory: Bool = false
    var inherit_tab_directory: Bool = false
    var inherit_split_directory: Bool = false
    var window_theme: UnsafePointer<CChar>! = nil
    var window_title_font_family: UnsafePointer<CChar>! = nil
}

nonisolated public struct ConfigAtom {
    var data: UnsafePointer<UInt8>! = nil
    var bits: UInt64 = 0
    var kind: UInt8 = 0
}

nonisolated public struct ConfigMetric {
    var value: Double = 0
    var kind: ConfigMetricKind = .init()
}

nonisolated public struct ConfigAxes {
    var axes: UnsafeMutablePointer<RasterFontAxis>! = nil
    var count: Int = 0
    var capacity: Int = 0
}

nonisolated public struct ConfigPaths {
    var owner: UnsafeMutableRawPointer! = nil
}

nonisolated public struct ConfigDirectory {
    var path: LaunchArg = .init()
    var tag: Int32 = 0
}

nonisolated public struct ConfigTheme {
    var light: LaunchArg = .init()
    var dark: LaunchArg = .init()
}

nonisolated public struct ConfigMappings {
    var owner: UnsafeMutableRawPointer! = nil
    var count: Int = 0
}

nonisolated public struct ConfigSourcesField {
    var owner: UnsafeMutableRawPointer! = nil
    var count: Int = 0
}

nonisolated public struct ConfigBoundaries {
    var points: UnsafeMutablePointer<UInt32>! = nil
    var count: Int = 0
    var defaults: UnsafePointer<UInt32>! = nil
    var default_count: Int = 0
}

nonisolated public struct ConfigPathEntry {
    var bytes: UnsafePointer<UInt8>! = nil
    var count: Int = 0
    var optional: Bool = false
}

nonisolated public struct ConfigStrings {
    var owner: UnsafeMutableRawPointer! = nil
    var overwrite_next: Bool = false
}

nonisolated public struct ConfigFieldInput {
    var offset: Int = 0
    var choices: UnsafePointer<CChar>! = nil
    var choices_len: Int = 0
    var kind: ConfigFieldKind = .init()
    var enum_first: Int32 = 0
    var width: UInt8 = 0
    var scalar_bytes: UInt8 = 0
    var suggest_choices: Bool = false
    var tagged_scalar: Bool = false
    var flag_defaults: UInt64 = 0
    var default_text: LaunchArg = .init()
    var default_bits: UInt64 = 0
}

nonisolated public struct ConfigField {
    var input: ConfigFieldInput = .init()
    var order: Int = 0
    var key: UnsafePointer<CChar>! = nil
}

nonisolated public struct ConfigPaletteTarget {
    var colors: UnsafeMutablePointer<UInt32>! = nil
    var defaults: UnsafePointer<UInt32>! = nil
    var mask: UnsafeMutablePointer<UInt64>! = nil
}

nonisolated public struct ConfigMetadata {
    var diagnostics: UnsafePointer<DiagnosticRecord>! = nil
    var count: Int = 0
    var sources: UnsafeMutableRawPointer! = nil
    var theme: Int8 = 0
    var fields: UnsafePointer<ConfigField>! = nil
    var field_count: Int = 0
}

nonisolated public struct ConfigStorage {
    var metadata: ConfigMetadata = .init()
    var session: SessionDefaults = .init()
    var display: ConfigView = .init()
    var font_plan: UnsafeMutableRawPointer! = nil
    var font_points: Float = 0
}

nonisolated public struct OptionWrite {
    var config: UnsafeMutableRawPointer! = nil
    var arena: UnsafeRawPointer! = nil
    var failure: UInt16 = 0
    var error_name: UnsafePointer<CChar>! = nil
    var allocate_text: (@convention(c) (UnsafeMutableRawPointer?, Int) -> UnsafeMutablePointer<UInt8>?)! = nil
}

nonisolated public struct OptionCatalog {
    var fields: UnsafePointer<ConfigField>! = nil
    var count: Int = 0
    var fonts: UnsafePointer<FontResourcesRecord>! = nil
    var default_palette: UnsafePointer<UInt32>! = nil
}

nonisolated public struct OptionJournals {
    var sources: UnsafeMutablePointer<UnsafeMutableRawPointer?>! = nil
    var replay: UnsafeMutablePointer<UnsafeMutableRawPointer?>! = nil
    var palette: UnsafeMutablePointer<UInt8>! = nil
    var palette_len: Int = 0
}

nonisolated public struct OptionLayout {
    var defaults: UnsafeRawPointer! = nil
    var size: Int = 0
    var alignment: Int = 0
    var native_arena: Int = 0
    var diagnostics: Int = 0
    var sources: Int = 0
    var replay: Int = 0
    var palette: Int = 0
    var palette_len: Int = 0
    var appearance: Int = 0
    var font_plan: Int = 0
    var theme_dependent: Int = 0
    var palette_value: Int = 0
    var palette_mask: Int = 0
}

nonisolated public struct OptionEffectiveValues {
    var families: InlineArray<4, UnsafeMutablePointer<ConfigStrings>?> = .init(repeating: nil)
    var scroll_precision: UnsafeMutablePointer<Double>! = nil
    var scroll_discrete: UnsafeMutablePointer<Double>! = nil
    var split_opacity: UnsafeMutablePointer<Double>! = nil
    var contrast: UnsafeMutablePointer<Double>! = nil
    var faint_opacity: UnsafeMutablePointer<Double>! = nil
    var window_width: UnsafeMutablePointer<UInt32>! = nil
    var window_height: UnsafeMutablePointer<UInt32>! = nil
    var click_interval: UnsafeMutablePointer<UInt32>! = nil
}
