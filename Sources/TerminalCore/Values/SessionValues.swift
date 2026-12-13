nonisolated public struct SurfaceContext: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    init(_ value: UInt32 = 0) { rawValue = value }

    static let window = Self(0)
    static let tab = Self(1)
    static let split = Self(2)
}

/// Owned by the terminal grid and accessed under the session grid lock.
nonisolated final class SessionFrameInput {
    var pointer = FramePointer()
    var preedit: TerminalPreedit?
}

nonisolated public struct SurfaceInput {
    let frame: SessionFrameInput
    var wordCharacters: [UInt32] = []
    var baseline: UInt32 = 0
}

nonisolated public struct PanePadding: Sendable {
    var top: UInt32 = 0
    var bottom: UInt32 = 0
    var right: UInt32 = 0
    var left: UInt32 = 0
}

nonisolated public struct PaneGeometry: Sendable {
    var screen: SessionCellSize = .init()
    var cell: SessionCellSize = .init()
    var padding: PanePadding = .init()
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
    var wordCharacters: [UInt32] = []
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

nonisolated public struct PaneDefaults {
    var padding: PanePadding = .init()
    var points: Float = 0
    var columns: UInt32 = 0
    var rows: UInt32 = 0
    var balance: UInt8 = 0
}

nonisolated public struct SessionDefaults {
    var command: LaunchCommand = .unset
    var initial_command: LaunchCommand = .unset
    var layout: PaneDefaults = .init()
    var grid: SessionGridDefaults = .init()
    var term = [UInt8]()
    var trace_directory: [UInt8]?
    var enquiry = [UInt8]()
    var clipboard_write_limit: Int = 0
    var color_depth: UInt8 = 0
    var scroll_on_output: Bool = false
    var environment = [LaunchVariable]()
    var shell_integration: Int32 = 0
    var shell_features: UInt8 = 0
    var cursor_blink: Bool = false
    var inputs = [ConfigInput]()
    var directory: [UInt8]?
    var wait_after_command: Bool = false
    var policy: SessionPolicy = .init()
}

nonisolated public struct PanePlayback {
    var origin_ns: UInt64 = 0
    var deadline_ms: UInt64 = 0
    var started: Bool = false
    var pending: Bool = false
}
