nonisolated public struct TerminalColorScheme: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    init(_ value: UInt32 = 0) { rawValue = value }

    static let light = Self(0)
    static let dark = Self(1)
}

nonisolated public struct GraphemeArenaLayout {
    var bitmap: UInt32 = 0
    var chunks: UInt32 = 0
    var word_count: Int = 0
    var search_start: UnsafeMutablePointer<Int>! = nil
}

nonisolated public struct TerminalModeStorage {
    var values: UInt64 = 0
    var saved: UInt64 = 0
    var defaults: UInt64 = 0
    var mouse_tracking: UInt8 = 0
    var mouse_format: UInt8 = 0
}

nonisolated public struct TerminalScreens {
    var primary: UnsafeMutableRawPointer! = nil
    var alternate: UnsafeMutableRawPointer! = nil
    var active: UnsafeMutableRawPointer! = nil
    var alternate_generation: Int = 0
    var active_key: UInt8 = 0
}

nonisolated public struct TerminalDynamicColor {
    var override_rgb: UInt32 = 0
    var default_rgb: UInt32 = 0
}

nonisolated public struct TerminalColorBatchStorage {
    var palette: UnsafeMutablePointer<UInt32>! = nil
    var original: UnsafePointer<UnsafePointer<UInt32>?>! = nil
    var modified: UnsafeMutablePointer<UInt64>! = nil
    var foreground: UnsafeMutablePointer<TerminalDynamicColor>! = nil
    var background: UnsafeMutablePointer<TerminalDynamicColor>! = nil
    var cursor: UnsafeMutablePointer<TerminalDynamicColor>! = nil
    var context: UnsafeMutableRawPointer! = nil
    var append: (@convention(c) (UnsafeMutableRawPointer?, UnsafePointer<UInt8>?, Int) -> Bool)! = nil
    var append_xterm: (@convention(c) (UnsafeMutableRawPointer?, UnsafePointer<UInt8>?, Int, UnsafePointer<UInt8>?, Int) -> Bool)! = nil
    var changed: (@convention(c) (UnsafeMutableRawPointer?, UInt16, UInt32) -> Void)! = nil
    var unsupported: (@convention(c) (UnsafeMutableRawPointer?, UInt8, UInt16) -> Void)! = nil
    var flags: UnsafeMutablePointer<UInt16>! = nil
    var palette_dirty_mask: UInt16 = 0
}

nonisolated public struct CursorGrid {
    var x: UInt16 = 0
    var y: UInt16 = 0
    var columns: UInt16 = 0
    var rows: UInt16 = 0
}

nonisolated public struct CursorRegion {
    var top: UInt16 = 0
    var bottom: UInt16 = 0
    var left: UInt16 = 0
    var right: UInt16 = 0
}

nonisolated public struct TerminalGeometry {
    var cols: UInt16 = 0
    var rows: UInt16 = 0
    var width_px: UInt32 = 0
    var height_px: UInt32 = 0
    var scrolling_region: CursorRegion = .init()
}

nonisolated public struct GridSizeRequest {
    var cols: UInt16 = 0
    var rows: UInt16 = 0
    var cell_width: UInt32 = 0
    var cell_height: UInt32 = 0
    var has_pixels: Bool = false
}

nonisolated public struct PromptCursor {
    var row: UnsafeMutablePointer<UnsafeMutablePointer<UInt64>?>! = nil
    var column: UnsafeMutablePointer<UInt16>! = nil
    var semantic: UnsafeMutablePointer<UInt8>! = nil
    var clear_at_eol: UnsafeMutablePointer<Bool>! = nil
    var seen: UnsafeMutablePointer<Bool>! = nil
}

nonisolated public struct TerminalTextStorage {
    var bytes: UnsafeMutablePointer<UInt8>! = nil
    var length: Int = 0
    var capacity: Int = 0
}

nonisolated public struct TerminalBufferHeap {
    var owner: HistoryBlockAllocator = .init()
}

nonisolated public struct TerminalTabStorage {
    var cols: Int = 0
    var heap_length: Int = 0
    var owner: HistoryBlockAllocator = .init()
    var heap_bytes: UnsafeMutablePointer<UInt8>! = nil
    var inline_stops: InlineArray<64, UInt8> = .init(repeating: 0)
}

nonisolated public struct TerminalBuffers {
    var heap: TerminalBufferHeap = .init()
    var tabs: TerminalTabStorage = .init()
    var title: TerminalTextStorage = .init()
    var directory: TerminalTextStorage = .init()
}

nonisolated public struct PageReferenceStorage {
    var table: UnsafeMutablePointer<UInt16>! = nil
    var items: UnsafeMutableRawPointer! = nil
}

nonisolated public struct PageReferenceBounds {
    var capacity: UInt16 = 0
    var mask: UInt16 = 0
}

nonisolated public struct StyleChange {
    var rendition: UInt32 = 0
    var previous: UInt16 = 0
    var undo: UnsafeMutableRawPointer! = nil
}

nonisolated public struct PageReferenceItem {
    var bucket: UInt16 = 0
    var distance: UInt16 = 0
    var references: UInt16 = 0
}

nonisolated public struct PageReferenceLedger {
    var histogram: InlineArray<32, UInt16> = .init(repeating: 0)
    var maximum_distance: UInt16 = 0
    var next_id: UInt16 = 0
    var living: Int = 0
}

nonisolated public struct RefView {
    var table: UnsafeMutablePointer<UInt16>! = nil
    var items: UnsafeMutableRawPointer! = nil
    var context: UnsafeRawPointer! = nil
    var hash: (@convention(c) (UnsafeRawPointer?, UnsafeRawPointer?) -> UInt64)! = nil
    var equals: (@convention(c) (UnsafeRawPointer?, UnsafeRawPointer?, UnsafeRawPointer?) -> Bool)! = nil
    var deleted: (@convention(c) (UnsafeRawPointer?, UnsafeRawPointer?) -> Void)! = nil
    var capacity: UInt16 = 0
    var mask: UInt16 = 0
    var stride: UInt16 = 0
    var metadata_offset: UInt16 = 0
    var value_offset: UInt16 = 0
    var value_bytes: UInt16 = 0
}

nonisolated public struct PageHyperlinkInput {
    var uri: UnsafePointer<UInt8>! = nil
    var uri_length: Int = 0
    var explicit_id: UnsafePointer<UInt8>! = nil
    var id_length: Int = 0
    var implicit_id: UInt32 = 0
}

nonisolated public struct PageHyperlinkInternerStorage {
    var values: PageReferenceStorage = .init()
    var bounds: PageReferenceBounds = .init()
    var ledger: UnsafeMutablePointer<PageReferenceLedger>! = nil
    var strings: GraphemeArenaLayout = .init()
}

nonisolated public struct StyleTransfer {
    var source_items: UnsafeRawPointer! = nil
    var destination: PageReferenceStorage = .init()
    var ledger: UnsafeMutablePointer<PageReferenceLedger>! = nil
    var bounds: PageReferenceBounds = .init()
}

nonisolated public struct ScreenPageLinks {
    var prev: UnsafeMutablePointer<ScreenPageLinks>! = nil
    var next: UnsafeMutablePointer<ScreenPageLinks>! = nil
    var serial: UInt64 = 0
}

nonisolated public struct ScreenPageChain {
    var first: UnsafeMutablePointer<ScreenPageLinks>! = nil
    var last: UnsafeMutablePointer<ScreenPageLinks>! = nil
}

nonisolated public struct TerminalScrollImages {
    var placements: KittyPlacementAccess = .init()
    var tail: UnsafePointer<UnsafeMutablePointer<ScreenPageLinks>?>! = nil
    var dimensions: Int = 0
    var cell: KittyExtent = .init()
}

nonisolated public struct KittyDeleteAccess {
    var images: UnsafePointer<KittyImageStore>! = nil
    var tail: UnsafeMutablePointer<ScreenPageLinks>! = nil
    var cell: KittyExtent = .init()
    var dimensions: Int = 0
    var rows: UInt16 = 0
    var columns: UInt16 = 0
    var terminal_columns: UInt16 = 0
    var cursor_x: UInt16 = 0
    var cursor_y: UInt16 = 0
}

nonisolated public struct ScreenPageReader {
    var header: Int = 0
    var residency: Int = 0
    var dimensions: Int = 0
    var advise: Bool = false
}

nonisolated public struct ExportPages {
    var reader: UnsafePointer<ScreenPageReader>! = nil
    var allocator: HistoryBlockAllocator = .init()
}

nonisolated public struct ScreenViewport {
    var chain: ScreenPageChain = .init()
    var anchor: UnsafeMutablePointer<PagePosition>! = nil
    var reader: UnsafePointer<ScreenPageReader>! = nil
    var dimensions: Int = 0
    var total: Int = 0
    var height: Int = 0
    var offset: Int = 0
    var mode: UInt8 = 0
    var cached: Bool = false
}

nonisolated public struct ContentQuery {
    var chain: ScreenPageChain = .init()
    var reader: UnsafePointer<ScreenPageReader>! = nil
    var scalars: UnsafePointer<UInt32>! = nil
    var count: Int = 0
    var kind: UInt8 = 0
    var trim: Bool = false
    var semantic: Bool = false
}

nonisolated public struct SelectionRows {
    var first: UInt32 = 0
    var last: UInt32 = 0
    var row: UInt32 = 0
    var left: UInt16 = 0
    var right: UInt16 = 0
    var width: UInt16 = 0
}

nonisolated public struct GestureRange {
    var start: PagePosition = .init()
    var end: PagePosition = .init()
    var rectangle: Bool = false
}

nonisolated public struct TrackedSelection {
    var start: UnsafeMutablePointer<TrackedPinSlot>! = nil
    var end: UnsafeMutablePointer<TrackedPinSlot>! = nil
    var rectangle: Bool = false
}

nonisolated public struct ScreenClone {
    var store: UnsafeMutablePointer<TrackedPinStorage>! = nil
    var allocator: UnsafeRawPointer! = nil
    var first: UnsafeMutablePointer<ScreenPageLinks>! = nil
    var last: UnsafeMutablePointer<ScreenPageLinks>! = nil
    var active: UnsafePointer<PagePosition>! = nil
    var source_start: UnsafePointer<PagePosition>! = nil
    var source_end: UnsafePointer<PagePosition>! = nil
    var source_top: UnsafePointer<PagePosition>! = nil
    var dimensions: Int = 0
    var rectangle: Bool = false
}

nonisolated public struct ScreenClonePins {
    var cursor: UnsafeMutablePointer<TrackedPinSlot>! = nil
    var start: UnsafeMutablePointer<TrackedPinSlot>! = nil
    var end: UnsafeMutablePointer<TrackedPinSlot>! = nil
    var x: UInt16 = 0
    var y: UInt16 = 0
}

nonisolated public struct SavedCursorRegister {
    var style: InlineArray<7, UInt32> = .init(repeating: 0)
    var x: UInt16 = 0
    var y: UInt16 = 0
    var charset: UInt16 = 0
    var protected_cell: Bool = false
    var pending_wrap: Bool = false
    var origin: Bool = false
}

nonisolated public struct CursorPreferences {
    var is_default: Bool = false
    var default_style: UInt8 = 0
    var default_blink: UInt8 = 0
}

nonisolated public struct ActiveCursorStorage {
    var hyperlink: UnsafeMutableRawPointer! = nil
    var page_pin: UnsafeMutablePointer<PagePosition>! = nil
    var page_row: UnsafeMutablePointer<UInt64>! = nil
    var page_cell: UnsafeMutablePointer<UInt64>! = nil
    var style: InlineArray<7, UInt32> = .init(repeating: 0)
    var hyperlink_implicit_id: UInt32 = 0
    var x: UInt16 = 0
    var y: UInt16 = 0
    var style_id: UInt16 = 0
    var hyperlink_id: UInt16 = 0
    var cursor_style: UInt8 = 0
    var pending_wrap: UInt8 = 0
    var protected_cell: UInt8 = 0
    var semantic_content: UInt8 = 0
    var semantic_content_clear_eol: UInt8 = 0
}

nonisolated public struct QueryAttributes {
    var features: UnsafePointer<UInt16>! = nil
    var count: Int = 0
    var unit: UInt32 = 0
    var level: UInt16 = 0
    var device: UInt16 = 0
    var firmware: UInt16 = 0
    var cartridge: UInt16 = 0
}

nonisolated public struct QueryState {
    var cursor: UnsafePointer<ActiveCursorStorage>! = nil
    var modes: UnsafePointer<TerminalModeStorage>! = nil
    var geometry: UnsafePointer<TerminalGeometry>! = nil
    var text: UnsafePointer<UInt8>! = nil
    var length: Int = 0
    var attributes: QueryAttributes = .init()
    var size: GridSizeRequest = .init()
    var keyboard: UInt8 = 0
    var scheme: UInt8 = 0
    var gui: Bool = false
    var clipboard: Bool = false
    var visible: Bool = false
}

nonisolated public struct QueryResult {
    var stable: UnsafePointer<UInt8>! = nil
    var length: Int = 0
    var effect: UInt8 = 0
}

nonisolated public struct TerminalEditView {
    var cursor: UnsafeMutablePointer<ActiveCursorStorage>! = nil
    var access: UnsafePointer<ActiveCursorAccess>! = nil
    var geometry: UnsafeMutablePointer<TerminalGeometry>! = nil
    var terminal_revision: UnsafeMutablePointer<UInt64>! = nil
    var screen_revision: UnsafeMutablePointer<UInt64>! = nil
    var protection: UnsafeMutablePointer<UInt8>! = nil
    var stops: UnsafeMutablePointer<UInt8>! = nil
    var stop_bytes: Int = 0
    var modes: UInt64 = 0
    var interval: UInt8 = 0
}

nonisolated public struct ModeCommandResult {
    var effect: UInt8 = 0
    var enabled: Bool = false
    var screen_status: Int8 = 0
}

nonisolated public struct ScreenGridStorage {
    var pages: ScreenPageChain = .init()
    var page_serial: UInt64 = 0
    var page_serial_epoch: UInt64 = 0
    var page_size: Int = 0
    var page_compression: HistoryScan = .init()
    var limits: HistoryLimits = .init()
    var total_rows: Int = 0
    var tracked_pins: TrackedPinStorage = .init()
    var viewport: UInt8 = 0
    var viewport_pin: UnsafeMutablePointer<TrackedPinSlot>! = nil
    var viewport_pin_row_offset: HistoryOptionalWord = .init()
    var cols: UInt16 = 0
    var rows: UInt16 = 0
}

nonisolated public struct ScreenGridOptions {
    var cols: UInt16 = 0
    var rows: UInt16 = 0
    var max_bytes: Int = 0
    var max_lines: Int = 0
}

nonisolated public struct ScreenGridLifetime {
    var storage: HistoryNodeStorage = .init()
    var grid: UnsafeMutablePointer<ScreenGridStorage>! = nil
    var allocator: UnsafeRawPointer! = nil
}

nonisolated public struct ActiveScrollFields {
    var history: HistoryRowEdit = .init()
    var cursor: UnsafeMutablePointer<ActiveCursorStorage>! = nil
    var access: UnsafePointer<ActiveCursorAccess>! = nil
    var revision: UnsafeMutablePointer<UInt64>! = nil
    var images_dirty: UnsafeMutablePointer<Bool>! = nil
    var no_history: Bool = false
}

nonisolated public struct ScreenPool {
    var owner: UnsafeMutableRawPointer! = nil
}

nonisolated public struct ScreenPools {
    var alloc: HistoryBlockAllocator = .init()
    var nodes: ScreenPool = .init()
    var pages: ScreenPool = .init()
    var vm_tag: UInt8 = 0
}

nonisolated public struct ScreenPages {
    var pool: ScreenPools = .init()
    var grid: ScreenGridStorage = .init()
    var pause_integrity_checks: Int = 0
}

nonisolated public struct ScreenImages {
    var generation: UInt64 = 0
    var images: KittyResidentImages = .init()
    var placements: KittyPlacementTable = .init()
    var loading: UnsafeMutablePointer<KittyPending>! = nil
    var image_limits: KittyInputPolicy = .init()
    var budget: ImageBudget = .init()
    var completion_peak_bytes: Int = 0
    var next_image_id: UInt32 = 0
    var next_internal_placement_id: UInt32 = 0
    var dirty: Bool = false
}

nonisolated public struct SemanticPrompt {
    var seen: Bool = false
    var click: UInt8 = 0
}

nonisolated public struct ScreenRecord {
    var io: IOContext = .init()
    var alloc: HistoryBlockAllocator = .init()
    var pages: ScreenPages = .init()
    var cursor: ActiveCursorStorage = .init()
    var tracked_selection: TrackedSelection = .init()
    var kitty_images: ScreenImages = .init()
    var accessibility_revision: UInt64 = 0
    var saved_cursor: SavedCursorRegister = .init()
    var charset: UInt16 = 0
    var no_scrollback: Bool = false
    var has_saved_cursor: Bool = false
    var protected_mode: UInt8 = 0
    var kitty_keyboard: KeyboardFlagStack = .init()
    var semantic_prompt: SemanticPrompt = .init()
    var dirty: UInt8 = 0
}

nonisolated public struct ActiveCursorAccess {
    var reader: ScreenPageReader = .init()
    var test_pages: UnsafePointer<HistoryBlockAllocator>! = nil
}

nonisolated public struct ScreenFactory {
    var lifetime: UnsafePointer<ActiveCursorAccess>! = nil
    var io: IOContext = .init()
    var allocator: HistoryBlockAllocator = .init()
    var options: ScreenGridOptions = .init()
    var image_policy: KittyInputPolicy = .init()
    var image_budget: Int = 0
}

nonisolated public struct ScreenSwitchCursor {
    var cursor: UnsafeMutablePointer<ActiveCursorStorage>! = nil
    var saved: UnsafeMutablePointer<SavedCursorRegister>! = nil
    var has_saved: UnsafeMutablePointer<Bool>! = nil
    var charset: UnsafeMutablePointer<UInt16>! = nil
    var revision: UnsafeMutablePointer<UInt64>! = nil
}

nonisolated public struct ScreenSwitchState {
    var context: UnsafeMutableRawPointer! = nil
    var current: ScreenSwitchCursor = .init()
    var access: UnsafePointer<ActiveCursorAccess>! = nil
    var modes: UnsafeMutablePointer<TerminalModeStorage>! = nil
    var geometry: UnsafeMutablePointer<TerminalGeometry>! = nil
    var revision: UnsafeMutablePointer<UInt64>! = nil
    var screens: UnsafeMutablePointer<TerminalScreens>! = nil
    var factory: ScreenFactory = .init()
    var scroll_epoch: UnsafeMutablePointer<UInt64>! = nil
    var viewport_fraction: UnsafeMutablePointer<Double>! = nil
    var dirty_byte: UnsafeMutablePointer<UInt8>! = nil
    var clear_screen: (@convention(c) (UnsafeMutableRawPointer?) -> Void)! = nil
    var clear_mask: UInt8 = 0
}

nonisolated public struct TerminalStart {
    var screens: UnsafeMutablePointer<TerminalScreens>! = nil
    var primary: ScreenFactory = .init()
    var heap: TerminalBufferHeap = .init()
    var preferences: UnsafeMutablePointer<CursorPreferences>! = nil
    var default_modes: UInt64 = 0
    var cols: UInt16 = 0
    var rows: UInt16 = 0
    var cursor_style: UInt8 = 0
    var cursor_blink: UInt8 = 0
}

nonisolated public struct ScreenResizeFields {
    var grid: UnsafeMutablePointer<PageGridResize>! = nil
    var allow: (@convention(c) (Bool) -> Bool)! = nil
    var pins: UnsafeMutablePointer<TrackedPinStorage>! = nil
    var cursor: UnsafeMutablePointer<ActiveCursorStorage>! = nil
    var access: UnsafePointer<ActiveCursorAccess>! = nil
    var saved: UnsafeMutablePointer<SavedCursorRegister>! = nil
    var tail: UnsafePointer<UnsafeMutablePointer<ScreenPageLinks>?>! = nil
    var rows: UnsafePointer<UInt16>! = nil
    var cols: UnsafePointer<UInt16>! = nil
    var revision: UnsafeMutablePointer<UInt64>! = nil
    var images_dirty: UnsafeMutablePointer<Bool>! = nil
    var no_history: Bool = false
    var redraw: UInt8 = 0
}

nonisolated public struct GridResizeResult {
    var status: UInt8 = 0
    var report: Bool = false
}

nonisolated public struct GridResizeOperations {
    var replacement: ScreenFactory = .init()
    var primary: UnsafeMutablePointer<ScreenResizeFields>! = nil
    var alternate: UnsafeMutablePointer<ScreenResizeFields>! = nil
    var revision: UnsafeMutablePointer<UInt64>! = nil
    var scroll_epoch: UnsafeMutablePointer<UInt64>! = nil
    var viewport_fraction: UnsafeMutablePointer<Double>! = nil
    var buffers: UnsafeMutablePointer<TerminalBuffers>! = nil
    var report_replacement: (@convention(c) (Bool) -> Void)! = nil
    var allow: (@convention(c) (UInt8) -> Bool)! = nil
    var redraw: UInt8 = 0
    var pull_scrollback: Bool = false
}

nonisolated public struct TerminalScrollFields {
    var screen: ActiveScrollFields = .init()
    var grid: CursorGrid = .init()
    var region: CursorRegion = .init()
    var journal: TerminalScrollJournal = .init()
    var revision: UnsafeMutablePointer<UInt64>! = nil
    var images: UnsafePointer<TerminalScrollImages>! = nil
}

nonisolated public struct GroundControls {
    var edit: TerminalEditView = .init()
    var modes: UnsafeMutablePointer<TerminalModeStorage>! = nil
    var preferences: UnsafeMutablePointer<CursorPreferences>! = nil
    var saved: UnsafeMutablePointer<SavedCursorRegister>! = nil
    var has_saved: UnsafeMutablePointer<Bool>! = nil
    var keyboard: UnsafeMutablePointer<KeyboardFlagStack>! = nil
    var previous: UInt32 = 0
    var visible: Bool = false
    var clipboard: Bool = false
    var linefeed_cr: Bool = false
}

nonisolated public struct GroundTextBatch {
    var stream: UnsafeMutableRawPointer! = nil
    var native: UnsafeMutablePointer<GroundControls>! = nil
    var scalars: UnsafeMutablePointer<UInt32>! = nil
    var controls: ((UnsafeMutableRawPointer?, UnsafeMutablePointer<ScalarPrintScreen>?, UnsafePointer<UInt32>?, Int, UInt8) -> Void)! = nil
}

nonisolated public struct ReflowMetrics {
    var rollback_compressions: Int = 0
    var grapheme_preflight_allocations: Int = 0
    var grapheme_set_attempts: Int = 0
    var grapheme_allocation_retries: Int = 0
    var hyperlink_intern_attempts: Int = 0
}

nonisolated public struct RunColumn {
    var marks: UnsafePointer<UInt32>! = nil
    var mark_count: Int = 0
    var scalar: UInt32 = 0
    var replacement: UInt32 = 0
    var foreground: UInt32 = 0
    var underline: UInt32 = 0
    var style_id: UInt16 = 0
    var style_flags: UInt16 = 0
    var face: UInt16 = 0
    var spacer: Bool = false
    var plain: Bool = false
    var grapheme: Bool = false
}

nonisolated public struct RunSpan {
    var first_scalar: Int = 0
    var scalar_count: Int = 0
    var offset: UInt16 = 0
    var columns: UInt16 = 0
    var face: UInt16 = 0
}

nonisolated public struct RunFonts {
    var context: UnsafeMutableRawPointer! = nil
    var cache: UnsafePointer<FontMatchTable>! = nil
    var load: ((UnsafeMutableRawPointer?, FontMatch) -> Int32)! = nil
    var supports: (@convention(c) (UnsafeMutableRawPointer?, UInt16, UInt32, UInt8) -> Bool)! = nil
}

nonisolated public struct DiagnosticRecord {
    var key: UnsafePointer<CChar>! = nil
    var detail: UnsafePointer<CChar>! = nil
    var source: UnsafePointer<CChar>! = nil
    var key_len: Int = 0
    var detail_len: Int = 0
    var source_len: Int = 0
    var line: Int = 0
    var location: UInt8 = 0
}

nonisolated public struct LaunchArg {
    var bytes: UnsafePointer<UInt8>! = nil
    var count: Int = 0
}

nonisolated public struct TextRange {
    var location: UInt = 0
    var length: UInt = 0
}

nonisolated public struct FrameScrollJournal {
    var serial: UInt64 = 0
    var epoch: UInt64 = 0
    var viewport_serial: UInt64 = 0
    var viewport_fraction: Double = 0
    var events: InlineArray<16, ScrollEvent> = .init(repeating: .init())
    var viewport_precision: Bool = false
    var viewport_animate: Bool = false
}

nonisolated public struct GridPalette {
    var original: UnsafePointer<UInt32>! = nil
    var mask: InlineArray<4, UInt64> = .init(repeating: 0)
    var current: InlineArray<256, UInt32> = .init(repeating: 0)
}

nonisolated public struct GridColors {
    var palette: GridPalette = .init()
    var background: TerminalDynamicColor = .init()
    var foreground: TerminalDynamicColor = .init()
    var cursor: TerminalDynamicColor = .init()
}

nonisolated public struct NativeTerminalGrid {
    var accessibility_revision: UInt64 = 0
    var scroll_state: FrameScrollJournal = .init()
    var screens: TerminalScreens = .init()
    var buffers: TerminalBuffers = .init()
    var colors: GridColors = .init()
    var modes: TerminalModeStorage = .init()
    var geometry: TerminalGeometry = .init()
    var previous_scalar: UInt32 = 0
    var mouse_shape: Int32 = 0
    var flags: UInt16 = 0
    var status_display: UInt8 = 0
    var cursor: CursorPreferences = .init()
    var password_input: Bool = false
}

nonisolated public struct TerminalAllocation {
    var bytes: Int = 0
    var alignment: Int = 0
}

nonisolated public struct LaunchCommand {
    var shell: UnsafePointer<CChar>! = nil
    var shell_len: Int = 0
    var arguments: UnsafePointer<LaunchArg>! = nil
    var count: Int = 0
}

nonisolated public struct LaunchVariable {
    var key: LaunchArg = .init()
    var value: LaunchArg = .init()
}

nonisolated public struct SessionGridDefaults {
    var foreground: ConfigColor = .init()
    var background: ConfigColor = .init()
    var cursor: ConfigColor = .init()
    var palette: UnsafePointer<ConfigColor>! = nil
    var image_budget: Int = 0
    var scrollback_bytes: Int = 0
    var scrollback_lines: Int = 0
    var cursor_style: UInt8 = 0
    var cursor_blink: Int8 = 0
    var has_cursor: Bool = false
    var has_scrollback_bytes: Bool = false
    var has_scrollback_lines: Bool = false
    var grapheme_clusters: Bool = false
    var scrollback_compression: Bool = false
}

nonisolated public struct PaneRegion {
    var x: Double = 0
    var y: Double = 0
    var width: Double = 0
    var height: Double = 0
    var clip_x: UInt = 0
    var clip_y: UInt = 0
    var clip_width: UInt = 0
    var clip_height: UInt = 0
    var generation: UInt64 = 0
}

nonisolated public struct CursorVisibility {
    var style: UInt8 = 0
    var in_viewport: Bool = false
    var preedit: Bool = false
    var password: Bool = false
    var visible: Bool = false
    var focused: Bool = false
    var blinking: Bool = false
    var blink_phase: Bool = false
}

nonisolated public struct CursorDecision {
    var style: UInt8 = 0
    var needs_blink: Bool = false
}

nonisolated public struct CursorPaint {
    var defaults: RowPaintColors = .init()
    var cell: RowPaintColors = .init()
    var color: UInt32 = 0
    var text: UInt32 = 0
    var override_color: UInt32 = 0
    var opacity: Double = 0
    var column: UInt16 = 0
    var focused: Bool = false
    var inverse: Bool = false
    var wide_cell: Bool = false
    var spacer_tail: Bool = false
    var viewport_tail: Bool = false
}

nonisolated public struct CursorOverlay {
    var glyph_color: UInt32 = 0
    var text_color: UInt32 = 0
    var glyph_column: UInt16 = 0
    var text_column: UInt16 = 0
    var glyph_width: UInt8 = 0
    var wide_text: Bool = false
}

nonisolated public struct AtlasGlyph {
    var region: AtlasRegion = .init()
    var offset_x: Int32 = 0
    var offset_y: Int32 = 0
}

nonisolated public struct LoadedFace {
    var owner: UnsafeMutableRawPointer! = nil
    var font: UnsafeMutableRawPointer! = nil
    var colors: UnsafeMutableRawPointer! = nil
    var bold_width: Double = 0
}
