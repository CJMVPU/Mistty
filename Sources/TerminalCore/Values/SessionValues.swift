nonisolated public struct SessionIOOperation: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    init(_ value: UInt8 = 0) { rawValue = value }

    static let colorSchemeReport = Self(0)
    static let visibilityReport = Self(1)
    static let crash = Self(2)
    static let changeConfig = Self(3)
    static let resize = Self(4)
    static let sizeReport = Self(5)
    static let clearScreen = Self(6)
    static let scrollViewport = Self(7)
    static let jumpToPrompt = Self(8)
    static let startSynchronizedOutput = Self(9)
    static let linefeedMode = Self(10)
    static let focused = Self(11)
    static let writeSmall = Self(12)
    static let writeStable = Self(13)
    static let writeAlloc = Self(14)
}

nonisolated public struct SurfaceContext: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    init(_ value: UInt32 = 0) { rawValue = value }

    static let window = Self(0)
    static let tab = Self(1)
    static let split = Self(2)
}

nonisolated public struct IOContext {
    var userdata: UnsafeMutableRawPointer! = nil
    var vtable: UnsafeRawPointer! = nil
}

nonisolated public struct SurfaceInput {
    var pointer: UnsafeMutablePointer<FramePointer>! = nil
    var preedit: UnsafeMutablePointer<UnsafeMutableRawPointer?>! = nil
    var word_chars: UnsafePointer<UInt32>! = nil
    var word_count: Int = 0
    var baseline: UInt32 = 0
}

nonisolated public struct OwnedIOBuffer {
    var bytes: UnsafeMutablePointer<UInt8>! = nil
    var count: Int = 0
}

nonisolated public struct PanePadding {
    var top: UInt32 = 0
    var bottom: UInt32 = 0
    var right: UInt32 = 0
    var left: UInt32 = 0
}

nonisolated public struct PaneGeometry {
    var screen: SessionCellSize = .init()
    var cell: SessionCellSize = .init()
    var padding: PanePadding = .init()
}

nonisolated public struct SessionIOCommandPayload {
    private enum Value {
        case empty
        case small(InlineArray<38, UInt8>)
        case buffer(OwnedIOBuffer)
        case configuration(UnsafeMutableRawPointer?)
        case offset(Int)
        case size(PaneGeometry)
    }
    private var value: Value = .empty
    init() {}

    init(small: InlineArray<38, UInt8>) { value = .small(small) }
    var small: InlineArray<38, UInt8> {
        get { if case let .small(item) = value { return item }; return .init(repeating: 0) }
        set { value = .small(newValue) }
    }

    init(buffer: OwnedIOBuffer) { value = .buffer(buffer) }
    var buffer: OwnedIOBuffer {
        get { if case let .buffer(item) = value { return item }; return .init() }
        set { value = .buffer(newValue) }
    }

    init(configuration: UnsafeMutableRawPointer?) { value = .configuration(configuration) }
    var configuration: UnsafeMutableRawPointer! {
        get { if case let .configuration(item) = value { return item }; return nil }
        set { value = .configuration(newValue) }
    }

    init(offset: Int) { value = .offset(offset) }
    var offset: Int {
        get { if case let .offset(item) = value { return item }; return 0 }
        set { value = .offset(newValue) }
    }

    init(size: PaneGeometry) { value = .size(size) }
    var size: PaneGeometry {
        get { if case let .size(item) = value { return item }; return .init() }
        set { value = .size(newValue) }
    }
}

nonisolated public struct SessionIOCommand {
    var kind: SessionIOOperation = .init()
    var flags: UInt8 = 0
    var payload: SessionIOCommandPayload = .init()
}

nonisolated public struct SurfaceTextView {
    var grid: UnsafeMutablePointer<ScreenGridStorage>! = nil
    var images_dirty: UnsafeMutablePointer<Bool>! = nil
    var scroll_serial: UnsafeMutablePointer<UInt64>! = nil
    var scroll_fraction: UnsafeMutablePointer<Double>! = nil
    var scroll_precision: UnsafeMutablePointer<Bool>! = nil
    var scroll_animate: UnsafeMutablePointer<Bool>! = nil
    var pages: ExportPages = .init()
    var selection: TrackedSelection = .init()
    var word_chars: UnsafePointer<UInt32>! = nil
    var word_count: Int = 0
    var terminal_epoch: UInt64 = 0
    var screen_epoch: UInt64 = 0
    var screen_generation: UInt64 = 0
    var alternate: Bool = false
    var cell_width: UInt32 = 0
    var cell_height: UInt32 = 0
    var baseline: UInt32 = 0
    var left: UInt32 = 0
    var top: UInt32 = 0
    var scale_x: Float = 0
    var scale_y: Float = 0
    var mouse_x: UInt16 = 0
    var mouse_y: UInt16 = 0
}

nonisolated public struct RasterFontSize: Sendable {
    var points: Float = 0
    var xdpi: UInt16 = 0
    var ydpi: UInt16 = 0
}

nonisolated public struct PaneLayout {
    var geometry: PaneGeometry = .init()
    var explicit_padding: PanePadding = .init()
    var font: RasterFontSize = .init()
    var scale_x: Float = 0
    var scale_y: Float = 0
    var default_points: Float = 0
    var window_columns: UInt32 = 0
    var window_rows: UInt32 = 0
    var balance: UInt8 = 0
    var adjusted: Bool = false
}

nonisolated public struct SessionPolicy {
    var remaps: ConfigKeyRemaps = .init()
    var option_as_alt: UInt8 = 0
    var confirm_always: Bool = false
    var confirm_away_from_prompt: Bool = false
    var title_report: Bool = false
    var protect_paste: Bool = false
    var trust_bracketed_paste: Bool = false
    var clipboard_read: UInt8 = 0
    var clipboard_write: UInt8 = 0
}

nonisolated public struct SessionStatus {
    var layout: PaneLayout = .init()
    var session_id: UInt64 = 0
    var initial_session: Bool = false
    var core_started: Bool = false
    var focused: Bool = false
    var visible: Bool = false
    var dark: Bool = false
    var child_exited: Bool = false
    var faulted: Bool = false
    var read_only: Bool = false
    var policy: SessionPolicy = .init()
    var selection_scroll_active: Bool = false
    var pressed_key: InputKey = .init()
    var has_pressed_key: Bool = false
    var pressed_buttons: UInt16 = 0
    var pointer_x: Float = 0
    var pointer_y: Float = 0
}

nonisolated public struct PaneDefaults {
    var padding: PanePadding = .init()
    var points: Float = 0
    var columns: UInt32 = 0
    var rows: UInt32 = 0
    var balance: UInt8 = 0
}

nonisolated public struct SessionDefaults {
    var command: LaunchCommand = .init()
    var initial_command: LaunchCommand = .init()
    var layout: PaneDefaults = .init()
    var grid: SessionGridDefaults = .init()
    var term: LaunchArg = .init()
    var trace_directory: LaunchArg = .init()
    var enquiry: LaunchArg = .init()
    var clipboard_write_limit: Int = 0
    var color_depth: UInt8 = 0
    var scroll_on_output: Bool = false
    var environment: UnsafePointer<LaunchVariable>! = nil
    var environment_count: Int = 0
    var shell_integration: Int32 = 0
    var shell_features: UInt8 = 0
    var cursor_blink: Bool = false
    var claude_compatibility: Bool = false
    var inputs: UnsafePointer<ConfigInput>! = nil
    var input_count: Int = 0
    var directory: UnsafePointer<UInt8>! = nil
    var directory_len: Int = 0
    var wait_after_command: Bool = false
    var policy: SessionPolicy = .init()
}

nonisolated public struct RuntimeConfig {
    var mailbox: UnsafeMutableRawPointer! = nil
    var fonts: FontRegistry = .init()
}

nonisolated public struct SessionIO {
    var grid: UnsafeMutablePointer<NativeTerminalGrid>! = nil
    var lock: UnsafeMutableRawPointer! = nil
    var geometry: PaneGeometry = .init()
    var revision: UInt64 = 0
    var input: SurfaceInput = .init()
}

nonisolated public struct SessionHost {
    var app: UnsafeMutablePointer<RuntimeConfig>! = nil
    var userdata: UnsafeMutableRawPointer! = nil
    var pane_font: FontGridRef = .init()
    var io: UnsafeMutablePointer<SessionIO>! = nil
    var status: UnsafeMutablePointer<SessionStatus>! = nil
    var mailbox_cancel: Bool = false
}

nonisolated public struct PanePlayback {
    var origin_ns: UInt64 = 0
    var deadline_ms: UInt64 = 0
    var started: Bool = false
    var pending: Bool = false
}
