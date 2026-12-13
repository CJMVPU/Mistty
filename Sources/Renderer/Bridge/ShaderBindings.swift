import MisttyGPU

nonisolated public struct CursorMotionTarget {
    var cell_width: UInt32 = 0
    var cell_height: UInt32 = 0
    var padding_left: UInt32 = 0
    var padding_top: UInt32 = 0
    var width: UInt32 = 0
    var height: UInt32 = 0
    var grid_x: UInt16 = 0
    var grid_y: UInt16 = 0
    var bearing_x: Int16 = 0
    var bearing_y: Int16 = 0
    var color: ShaderUchar4 = .init()
    var style: UInt8 = 0
    var mode: UInt8 = 0
}

nonisolated public struct MisttyGPUFramePlan {
    var target: UnsafeMutableRawPointer! = nil
    var readback: UnsafeMutableRawPointer! = nil
    var uniforms: UnsafeMutablePointer<MisttyGPUUniforms>! = nil
    var region: UnsafePointer<PaneRegion>! = nil
    var cells: CellUploadInput = .init()
    var stats: UnsafeMutablePointer<MisttyGPUOverlayStats>! = nil
    var scroll: ScrollInput = .init()
    var presentation: Double = 0
    var scene_status: UnsafeMutablePointer<MisttyGPUSceneStatus>! = nil
    var clear_target: Bool = false
}

nonisolated public struct CellBatch {
    var preedit: UnsafeMutableRawPointer! = nil
    var trace: UnsafeMutableRawPointer! = nil
    var grid: UnsafePointer<RenderFontGrid>! = nil
    var uniforms: UnsafeMutablePointer<MisttyGPUUniforms>! = nil
    var dirty: UnsafeMutablePointer<Bool>! = nil
    var rows: UInt16 = 0
    var columns: UInt16 = 0
    var cursor_x: UInt16 = 0
    var cursor_y: UInt16 = 0
    var full: Bool = false
    var extend: Bool = false
    var inspect_edges: Bool = false
    var break_cursor: Bool = false
    var thicken: Bool = false
    var strength: UInt8 = 0
    var source: UnsafePointer<RenderRowSource>! = nil
    var links: UnsafePointer<FrameLink>! = nil
    var link_count: Int = 0
    var palette: UnsafePointer<UInt32>! = nil
    var bold: UInt32 = 0
    var paint: RowPaintConfig = .init()
    var visibility: CursorVisibility = .init()
    var cursor: CursorPaint = .init()
    var cursor_word: UInt64 = 0
    var blink_needed: UnsafeMutablePointer<Bool>! = nil
}

nonisolated public struct RenderTextStyle {
    var background: ShaderUchar4 = .init()
    var min_contrast: Float = 0
    var display_p3: Bool = false
    var linear_blending: Bool = false
    var linear_correction: Bool = false
    var compress: Bool = false
    var defaults: CellBatch = .init()
    var frame_latency: Float = 0
    var effect_mode: UInt8 = 0
    var link_url: Bool = false
    var scroll_output: Bool = false
    var smooth_scroll: Bool = false
    var cursor_effect: Bool = false
    var glass: Bool = false
}
