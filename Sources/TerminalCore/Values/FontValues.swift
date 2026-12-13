nonisolated public struct SpritePathVerb: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    init(_ value: UInt32 = 0) { rawValue = value }

    static let move = Self(0)
    static let line = Self(1)
    static let cubic = Self(2)
    static let arc = Self(3)
    static let close = Self(4)
}

nonisolated public struct RasterFontAxis {
    var id: UInt32 = 0
    var value: Double = 0
}

nonisolated public struct FontRange {
    var first: UInt32 = 0
    var last: UInt32 = 0
}

nonisolated public struct FontResourcesRecord {
    var bundled: UnsafePointer<UInt8>! = nil
    var symbols: UnsafePointer<UInt8>! = nil
    var bundled_len: Int = 0
    var symbols_len: Int = 0
    var sprites: UnsafePointer<FontRange>! = nil
    var sprite_count: Int = 0
}

nonisolated public struct FontMatchTable {
    var slots: UnsafeMutablePointer<UInt64>! = nil
    var used: Int = 0
    var capacity: Int = 0
}

nonisolated public struct FontMatch {
    var scalar: UInt32 = 0
    var style: UInt8 = 0
    var presentation: UInt8 = 0
}

nonisolated public struct FontFaceMetrics {
    var px_per_em: Double = 0
    var cell_width: Double = 0
    var ascent: Double = 0
    var descent: Double = 0
    var line_gap: Double = 0
    var underline_position: Double = 0
    var underline_thickness: Double = 0
    var strikethrough_position: Double = 0
    var strikethrough_thickness: Double = 0
    var cap_height: Double = 0
    var ex_height: Double = 0
    var ascii_height: Double = 0
    var ic_width: Double = 0
}

nonisolated public struct FontCellMetrics {
    var cell_width: UInt32 = 0
    var cell_height: UInt32 = 0
    var cell_baseline: UInt32 = 0
    var underline_position: UInt32 = 0
    var underline_thickness: UInt32 = 0
    var strikethrough_position: UInt32 = 0
    var strikethrough_thickness: UInt32 = 0
    var overline_position: Int32 = 0
    var overline_thickness: UInt32 = 0
    var box_thickness: UInt32 = 0
    var cursor_thickness: UInt32 = 0
    var cursor_height: UInt32 = 0
    var icon_height: Double = 0
    var icon_height_single: Double = 0
    var face_width: Double = 0
    var face_height: Double = 0
    var face_y: Double = 0
}

nonisolated public struct FontMetricModifier {
    var field: UInt8 = 0
    var percent: Bool = false
    var value: Double = 0
}

nonisolated public struct ShapingUnit {
    var codepoint: UInt32 = 0
    var cluster: UInt32 = 0
}

nonisolated public struct ShapingRowBuffers {
    var columns: UnsafeMutablePointer<RunColumn>! = nil
    var spans: UnsafeMutablePointer<RunSpan>! = nil
}

nonisolated public struct ShapedCell {
    var x: UInt16 = 0
    var x_offset: Int16 = 0
    var y_offset: Int16 = 0
    var glyph_index: UInt32 = 0
}

nonisolated public struct ShapingRun {
    var hash: UInt64 = 0
    var attributes: UnsafeRawPointer! = nil
    var units: UnsafePointer<ShapingUnit>! = nil
    var count: Int = 0
}

nonisolated public struct ShapingResult {
    var cells: UnsafePointer<ShapedCell>! = nil
    var count: Int = 0
    var hit: Bool = false
}

nonisolated public struct SpritePathElement {
    var verb: SpritePathVerb = .init()
    var x: Double = 0
    var y: Double = 0
    var a: Double = 0
    var b: Double = 0
    var c: Double = 0
    var d: Double = 0
}

nonisolated public struct FontGridRef {
    var key: UnsafeMutableRawPointer! = nil
    var grid: UnsafeMutableRawPointer! = nil
    var cell: SessionCellSize = .init()
}

nonisolated public struct RenderFontGrid {
    var resource_id: UInt64 = 0
    var release_service: UnsafeMutableRawPointer! = nil
    var codepoints: UnsafeMutablePointer<FontMatchTable>! = nil
    var glyphs: UnsafeMutableRawPointer! = nil
    var atlas_grayscale: UnsafeMutableRawPointer! = nil
    var atlas_color: UnsafeMutableRawPointer! = nil
    var faces: UnsafeMutableRawPointer! = nil
    var lock: UnsafeMutableRawPointer! = nil
    var metrics: FontCellMetrics = .init()
}

nonisolated public struct FontRegistry {
    var owner: UnsafeMutableRawPointer! = nil
}
