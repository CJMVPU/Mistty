nonisolated public struct MisttyGPUTextureKind: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    init(_ value: UInt32 = 0) { rawValue = value }

    static let glyphMask = Self(0)
    static let colorGlyph = Self(1)
    static let image = Self(2)
}

nonisolated public struct ScreenEraseRange {
    var blank: UInt64 = 0
    var columns: UInt16 = 0
    var rows: UInt16 = 0
    var left: UInt16 = 0
    var end: UInt16 = 0
    var respect_protected: Bool = false
    var whole_rows: Bool = false
    var graphemes: PageCellMapLayout = .init()
    var arena: GraphemeArenaLayout = .init()
    var style_items: UnsafeMutableRawPointer! = nil
    var style_ledger: UnsafeMutablePointer<PageReferenceLedger>! = nil
    var hyperlinks: PageHyperlinkStorage = .init()
}

nonisolated public struct RowCopySpanRecord {
    var left: UInt16 = 0
    var end: UInt16 = 0
    var rows: UInt16 = 0
}

nonisolated public struct RenderGrapheme {
    var scalars: UnsafePointer<UInt32>! = nil
    var count: Int = 0
}

nonisolated public struct RenderTextRow {
    var cells: UnsafePointer<UInt64>! = nil
    var tails: UnsafePointer<RenderGrapheme>! = nil
    var columns: Int = 0
    var wraps: Bool = false
}

nonisolated public struct RenderTextSource {
    var context: UnsafeMutableRawPointer! = nil
    var row: ((UnsafeMutableRawPointer?, Int, UnsafeMutablePointer<RenderTextRow>?) -> Void)! = nil
    var write: (@convention(c) (UnsafeMutableRawPointer?, UnsafePointer<UInt8>?, UnsafePointer<UInt64>?, Int) -> Bool)! = nil
}

nonisolated public struct ScrollRect {
    var left: UInt16 = 0
    var top: UInt16 = 0
    var right: UInt16 = 0
    var bottom: UInt16 = 0
}

nonisolated public struct ScrollEvent {
    var rect: ScrollRect = .init()
    var rows: Int32 = 0
}

nonisolated public struct TerminalScrollJournal {
    var events: UnsafeMutablePointer<ScrollEvent>! = nil
    var serial: UnsafeMutablePointer<UInt64>! = nil
    var mask: Int = 0
}

nonisolated public struct RenderGlyphKey {
    var glyph: UInt32 = 0
    var face: UInt16 = 0
    var cell_width: UInt8 = 0
    var strength: UInt8 = 0
    var constraint: UInt8 = 0
    var thicken: Bool = false
}

nonisolated public struct CachedGlyph {
    var width: UInt32 = 0
    var height: UInt32 = 0
    var offset_x: Int32 = 0
    var offset_y: Int32 = 0
    var atlas_x: UInt32 = 0
    var atlas_y: UInt32 = 0
    var color: Bool = false
}

nonisolated public struct ScrollHitFrame: Sendable {
    var rects: InlineArray<4, InlineArray<4, Float>> = .init(repeating: .init(repeating: 0))
    var offsets: InlineArray<4, InlineArray<2, Float>> = .init(repeating: .init(repeating: 0))
    var count: UInt32 = 0
    var viewport: Int = 0
    var alternate: Bool = false
    var epoch: UInt64 = 0
    var serial: UInt64 = 0
    var width: UInt32 = 0
    var height: UInt32 = 0
}

nonisolated public struct FramePointer {
    var mods: UInt16 = 0
    var x: UInt16 = 0
    var y: UInt16 = 0
    var present: Bool = false
}

nonisolated public struct RowPaintCell {
    var foreground: UInt32 = 0
    var background: UInt32 = 0
    var codepoint: UInt32 = 0
    var explicit_background: Bool = false
    var inverse: Bool = false
    var faint: Bool = false
    var spacer_tail: Bool = false
    var underline_color: UInt32 = 0
    var underline: UInt8 = 0
    var link: Bool = false
    var overline: Bool = false
    var strike: Bool = false
    var invisible: Bool = false
    var preedit: Bool = false
    var grid_width: UInt8 = 0
    var constraint_width: UInt8 = 0
    var symbol: Bool = false
    var no_min_contrast: Bool = false
}

nonisolated public struct ShapedRowRun {
    var cells: UnsafePointer<ShapedCell>! = nil
    var count: Int = 0
    var offset: UInt16 = 0
    var face: UInt16 = 0
}

nonisolated public struct RowGlyph {
    var glyph: UInt32 = 0
    var color: UInt32 = 0
    var atlas_x: UInt32 = 0
    var atlas_y: UInt32 = 0
    var width: UInt32 = 0
    var height: UInt32 = 0
    var bearing_x: Int32 = 0
    var bearing_y: Int32 = 0
    var column: UInt16 = 0
    var face: UInt16 = 0
    var dx: Int16 = 0
    var dy: Int16 = 0
    var decoration: UInt8 = 0
    var atlas: UInt8 = 0
    var flags: UInt8 = 0
    var present: Bool = false
}

nonisolated public struct RowGlyphLookup {
    var context: UnsafeMutableRawPointer! = nil
    var cache: UnsafeRawPointer! = nil
    var load: ((UnsafeMutableRawPointer?, RenderGlyphKey, UInt16, Bool) -> Bool)! = nil
    var sprite_face: UInt16 = 0
    var strength: UInt8 = 0
    var thicken: Bool = false
}

nonisolated public struct RowPaintMatch {
    var first: UInt16 = 0
    var last: UInt16 = 0
    var current: Bool = false
}

nonisolated public struct RowPaintColors {
    var foreground: UInt32 = 0
    var background: UInt32 = 0
}

nonisolated public struct RowPaintConfig {
    var defaults: RowPaintColors = .init()
    var selection: RowPaintColors = .init()
    var search: RowPaintColors = .init()
    var current_search: RowPaintColors = .init()
    var background_opacity: Double = 0
    var visible_columns: UInt32 = 0
    var faint_alpha: UInt8 = 0
    var background_opacity_cells: Bool = false
}

nonisolated public struct RowPaintResult {
    var decorations: Int = 0
    var extend: Bool = false
}

nonisolated public struct RowWorkView {
    var cells: UnsafeMutablePointer<RowPaintCell>! = nil
    var matches: UnsafeMutablePointer<RowPaintMatch>! = nil
    var glyphs: UnsafeMutablePointer<RowGlyph>! = nil
    var cell_count: Int = 0
    var match_count: Int = 0
    var glyph_count: Int = 0
}

nonisolated public struct CellRowSource {
    var glyphs: UnsafeRawPointer! = nil
    var len: Int = 0
}

nonisolated public struct CellUploadInput {
    var rows: UnsafePointer<CellRowSource>! = nil
    var versions: UnsafePointer<UInt64>! = nil
    var backgrounds: UnsafeRawPointer! = nil
    var cursor_before: UnsafeRawPointer! = nil
    var cursor_after: UnsafeRawPointer! = nil
    var row_count: Int = 0
    var columns: Int = 0
    var glyph_count: Int = 0
    var revision: UInt64 = 0
    var row_generation: UInt64 = 0
    var background_revision: UInt64 = 0
    var invalidate: Bool = false
}

nonisolated public struct ScrollRegion {
    var rect: ScrollRect = .init()
    var shown: Float = 0
    var start: Float = 0
    var target: Float = 0
    var origin: Float = 0
    var velocity: Float = 0
    var began: Double = 0
}

nonisolated public struct ScrollMotionState {
    var regions: InlineArray<4, ScrollRegion> = .init(repeating: .init())
    var len: Int = 0
    var serial: UInt64 = 0
    var epoch: UInt64 = 0
    var viewport_serial: UInt64 = 0
    var viewport: Int = 0
    var sampled_at: Double = 0
    var rows: UInt16 = 0
    var cols: UInt16 = 0
    var alternate: Bool = false
    var initialized: Bool = false
    var sampled: Bool = false
    var animating: Bool = false
}

nonisolated public struct ScrollInput {
    var events: UnsafePointer<ScrollEvent>! = nil
    var capacity: Int = 0
    var serial: UInt64 = 0
    var epoch: UInt64 = 0
    var viewport_serial: UInt64 = 0
    var viewport: Int = 0
    var now: Double = 0
    var fraction: Double = 0
    var cell_height: Float = 0
    var rows: UInt16 = 0
    var cols: UInt16 = 0
    var alternate: Bool = false
    var enabled: Bool = false
    var animate: Bool = false
    var precision: Bool = false
}

nonisolated public struct ScrollHitJournal {
    var events: UnsafePointer<ScrollEvent>! = nil
    var capacity: Int = 0
    var serial: UInt64 = 0
    var epoch: UInt64 = 0
    var cell_width: Double = 0
    var cell_height: Double = 0
    var left: Double = 0
    var top: Double = 0
}

nonisolated public struct MisttyGPUOverlayStats {
    var instances: Int = 0
    var pixels: Int = 0
    var glyphs: Int = 0
    var copied: Int = 0
}

nonisolated public struct RenderCapturePlacement {
    var image_id: UInt32 = 0
    var x: Int32 = 0
    var y: Int32 = 0
    var z: Int32 = 0
    var width: UInt32 = 0
    var height: UInt32 = 0
    var cell_offset_x: UInt32 = 0
    var cell_offset_y: UInt32 = 0
    var source_x: UInt32 = 0
    var source_y: UInt32 = 0
    var source_width: UInt32 = 0
    var source_height: UInt32 = 0
}

nonisolated public struct MisttyGPUSceneStatus {
    var allocated_bytes: Int = 0
    var texture_count: Int = 0
    var active: Bool = false
    var repaint: Bool = false
    var freeze: Bool = false
}

nonisolated public struct RenderImageTexture {
    var texture: UnsafeMutableRawPointer! = nil
    var allocated_bytes: Int = 0
    var bytes_per_pixel: Int = 0
}

nonisolated public struct AtlasRegion {
    var x: UInt32 = 0
    var y: UInt32 = 0
    var width: UInt32 = 0
    var height: UInt32 = 0
}

nonisolated public struct RenderImageResources: Sendable {
    var bgra: UInt32 = 0
    var bgra_srgb: UInt32 = 0
    var release: (@convention(c) (UnsafeMutableRawPointer?) -> Void)! = nil
    var texture: (@Sendable (UnsafeMutableRawPointer?, MisttyGPUTextureKind, Int, Int, UnsafeRawPointer?, Int, UnsafeMutablePointer<RenderImageTexture>?) -> Bool)! = nil
}

nonisolated public struct RenderImagePixels {
    var data: UnsafeMutablePointer<UInt8>! = nil
    var owner: UnsafeMutableRawPointer! = nil
    var width: UInt32 = 0
    var height: UInt32 = 0
    var pixel_format: UInt8 = 0
}

nonisolated public struct RenderImageRecord {
    var pending: RenderImagePixels = .init()
    var texture: UnsafeMutableRawPointer! = nil
    var release: (@convention(c) (UnsafeMutableRawPointer?) -> Void)! = nil
    var texel_bytes: Int = 0
    var allocated_bytes: Int = 0
    var unloading: Bool = false
    var capture_selected: Bool = false
}

nonisolated public struct RenderImageEntry {
    var image: RenderImageRecord = .init()
    var generation: UInt64 = 0
}

nonisolated public struct RenderImageSlots {
    var occupied: UnsafeMutablePointer<UInt8>! = nil
    var keys: UnsafeMutablePointer<UInt32>! = nil
    var entries: UnsafeMutablePointer<RenderImageEntry>! = nil
    var capacity: Int = 0
    var count: Int = 0
    var removed: Int = 0
}

nonisolated public struct RenderImageAnchor {
    var image: UnsafePointer<KittyResidentImage>! = nil
    var placement: UnsafePointer<KittyPlacementRecord>! = nil
    var pin: UnsafePointer<TrackedPinSlot>! = nil
    var root: KittyPlacementKey = .init()
    var x: Int64 = 0
    var y: Int64 = 0
}

nonisolated public struct RenderPlacements {
    var items: UnsafeMutablePointer<RenderCapturePlacement>! = nil
    var count: Int = 0
    var capacity: Int = 0
    var below_background: UInt32 = 0
    var below_text: UInt32 = 0
}

nonisolated public struct RenderPlaceholder {
    var key: KittyPlacementKey = .init()
    var fragment: KittyPixelRect = .init()
    var cell: KittyExtent = .init()
    var x: Int32 = 0
    var y: Int32 = 0
}

nonisolated public struct RenderLayerEnds {
    var background: UInt32 = 0
    var text: UInt32 = 0
}

nonisolated public struct ScrollMultiplier {
    var precision: Double = 0
    var discrete: Double = 0
}

nonisolated public struct PreeditCell {
    var utf16_offset: Int = 0
    var column: Int = 0
    var codepoint: UInt32 = 0
    var wide: Bool = false
}

nonisolated public struct PreeditLayout {
    var cells: UnsafePointer<PreeditCell>! = nil
    var count: Int = 0
    var start: UInt16 = 0
    var end: UInt16 = 0
}

nonisolated public struct PreeditDraw {
    var context: UnsafeMutableRawPointer! = nil
    var text: ((UnsafeMutableRawPointer?, UInt32, UnsafeMutablePointer<RowGlyph>?) -> Bool)! = nil
    var underline: ((UnsafeMutableRawPointer?, UnsafeMutablePointer<RowGlyph>?) -> Bool)! = nil
    var append: (@convention(c) (UnsafeMutableRawPointer?, UInt16, Int) -> UnsafeMutableRawPointer?)! = nil
}

nonisolated public struct FrameHighlight {
    var first: UInt16 = 0
    var last: UInt16 = 0
    var tag: UInt8 = 0
}

nonisolated public struct FrameLink {
    var x: UInt16 = 0
    var y: UInt32 = 0
}

nonisolated public struct RenderRowSource {
    var words: UnsafePointer<UInt64>! = nil
    var styles: UnsafeRawPointer! = nil
    var marks: UnsafePointer<RenderGrapheme>! = nil
    var highlights: UnsafePointer<FrameHighlight>! = nil
    var count: Int = 0
    var match_count: Int = 0
    var first: Int32 = 0
    var last: Int32 = 0
    var prompt: Bool = false
}

nonisolated public struct CompositionGeometry {
    var cell_width: UInt32 = 0
    var cell_height: UInt32 = 0
    var terminal_width: UInt32 = 0
    var left: UInt32 = 0
    var top: UInt32 = 0
    var scale_x: Float = 0
    var scale_y: Float = 0
    var cursor_x: UInt16 = 0
    var cursor_y: UInt16 = 0
    var columns: UInt16 = 0
}

nonisolated public struct RenderStorageView {
    var grid_id: UInt64 = 0
    var scroll_bytes: UInt64 = 0
    var scroll_count: UInt64 = 0
    var grayscale_atlas: UnsafeRawPointer! = nil
    var color_atlas: UnsafeRawPointer! = nil
    var matches: FontMatchTable = .init()
    var glyphs: UnsafeRawPointer! = nil
    var textures: UnsafePointer<UnsafeRawPointer?>! = nil
    var texture_count: Int = 0
}

nonisolated public struct RenderSceneSettings {
    var grid: UnsafeMutableRawPointer! = nil
    var geometry: PaneGeometry = .init()
    var visible: Bool = false
    var focused: Bool = false
}
