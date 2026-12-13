nonisolated public struct KittyAnchorAction: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    init(_ value: UInt8 = 0) { rawValue = value }

    static let restore = Self(0)
    static let remove = Self(1)
    static let clipped = Self(2)
}

public typealias APCResize = (UnsafeMutableRawPointer?, UnsafeMutablePointer<APCStorage>?, Int) -> Bool

public typealias KittyPlaceholderWarning = @convention(c) (UInt32, UInt32, UInt32) -> Void

public typealias KittyDecode = @convention(c) (UnsafeMutablePointer<UInt8>?, Int) -> Int

nonisolated public struct KittyExtent {
    var width: UInt32 = 0
    var height: UInt32 = 0
}

nonisolated public struct KittyCellGrid {
    var cols: UInt32 = 0
    var rows: UInt32 = 0
}

nonisolated public struct KittyPixelOffset {
    var x: UInt32 = 0
    var y: UInt32 = 0
}

nonisolated public struct KittyPixelRect {
    var x: UInt32 = 0
    var y: UInt32 = 0
    var width: UInt32 = 0
    var height: UInt32 = 0
}

nonisolated public struct KittyPlacementSizing {
    var source: KittyPixelRect = .init()
    var offset: KittyPixelOffset = .init()
    var grid: KittyCellGrid = .init()
}

nonisolated public struct KittyPlacementLayout {
    var source: KittyPixelRect = .init()
    var offset: KittyPixelOffset = .init()
    var pixels: KittyExtent = .init()
    var grid: KittyCellGrid = .init()
}

nonisolated public struct KittyViewport {
    var x: Int64 = 0
    var y: Int64 = 0
    var columns: Int64 = 0
    var rows: Int64 = 0
}

nonisolated public struct KittyMargins {
    var top: UInt32 = 0
    var bottom: UInt32 = 0
    var left: UInt32 = 0
    var right: UInt32 = 0
}

nonisolated public struct KittyCursorMove {
    var indexes: UInt32 = 0
    var column: UInt32 = 0
}

nonisolated public struct KittyImageData {
    var pixels: UnsafePointer<UInt8>! = nil
    var byte_count: UInt64 = 0
}

nonisolated public struct KittyResidentImage {
    var id: UInt32 = 0
    var number: UInt32 = 0
    var width: UInt32 = 0
    var height: UInt32 = 0
    var format: UInt8 = 0
    var compression: UInt8 = 0
    var metadata: UInt32 = 0
    var data: KittyImageData = .init()
    var generation: UInt64 = 0
    var transmission: UInt64 = 0
    var animation: UnsafeMutablePointer<KittyAnimationRecord>! = nil
}

nonisolated public struct ResidentImageView {
    var records: UnsafePointer<KittyResidentImage>! = nil
    var count: Int = 0
}

nonisolated public struct KittyResidentImages {
    var records: UnsafeMutablePointer<KittyResidentImage>! = nil
    var slots: UnsafeMutablePointer<UInt64>! = nil
    var animated: UnsafeMutablePointer<UInt64>! = nil
    var count: Int = 0
    var capacity: Int = 0
}

nonisolated public struct ImageBudget {
    var reserved: UInt64 = 0
    var limit: UInt64 = 0
}

nonisolated public struct KittyPlaceholderRow {
    var memory: UnsafeMutablePointer<UInt8>! = nil
    var cells: UnsafePointer<UInt64>! = nil
    var styles: UnsafeRawPointer! = nil
    var graphemes: PageCellMapLayout = .init()
    var column: UInt32 = 0
    var end: UInt32 = 0
}

nonisolated public struct KittyPlaceholderRun {
    var column: UInt32 = 0
    var image: UInt32 = 0
    var placement: UInt32 = 0
    var row: UInt32 = 0
    var col: UInt32 = 0
    var width: UInt32 = 0
}

nonisolated public struct KittyFields {
    var values: InlineArray<52, UInt32> = .init(repeating: 0)
    var present: UInt64 = 0
}

nonisolated public struct KittyStorage {
    var fields: KittyFields = .init()
    var token: InlineArray<11, UInt8> = .init(repeating: 0)
    var token_count: UInt8 = 0
    var key: UInt8 = 0
    var stage: UInt8 = 0
    var action: UInt8 = 0
    var quiet: UInt8 = 0
}

nonisolated public struct KittyDeleteCommand {
    var image_id: UInt32 = 0
    var image_number: UInt32 = 0
    var placement_id: UInt32 = 0
    var x: UInt32 = 0
    var y: UInt32 = 0
    var frame: UInt32 = 0
    var z: Int32 = 0
    var kind: UInt8 = 0
    var delete_images: Bool = false
}

nonisolated public struct KittyTransmission {
    var format: UInt8 = 0
    var format_unknown: Bool = false
    var medium: UInt8 = 0
    var width: UInt32 = 0
    var height: UInt32 = 0
    var size: UInt32 = 0
    var offset: UInt32 = 0
    var image_id: UInt32 = 0
    var image_number: UInt32 = 0
    var placement_id: UInt32 = 0
    var compression: UInt8 = 0
    var more_chunks: Bool = false
    var usage: UInt32 = 0
}

nonisolated public struct KittyDisplay {
    var image_id: UInt32 = 0
    var image_number: UInt32 = 0
    var placement_id: UInt32 = 0
    var x: UInt32 = 0
    var y: UInt32 = 0
    var width: UInt32 = 0
    var height: UInt32 = 0
    var x_offset: UInt32 = 0
    var y_offset: UInt32 = 0
    var columns: UInt32 = 0
    var rows: UInt32 = 0
    var cursor_movement: UInt8 = 0
    var virtual_placement: Bool = false
    var parent_id: UInt32 = 0
    var parent_placement_id: UInt32 = 0
    var horizontal_offset: Int32 = 0
    var vertical_offset: Int32 = 0
    var z: Int32 = 0
}

nonisolated public struct KittyFrameCommand {
    var transmission: KittyTransmission = .init()
    var x: UInt32 = 0
    var y: UInt32 = 0
    var create_frame: UInt32 = 0
    var edit_frame: UInt32 = 0
    var gap_ms: Int32 = 0
    var composition_mode: UInt8 = 0
    var background: UInt32 = 0
}

nonisolated public struct KittyFrameComposition {
    var image_id: UInt32 = 0
    var image_number: UInt32 = 0
    var placement_id: UInt32 = 0
    var dest_frame: UInt32 = 0
    var source_frame: UInt32 = 0
    var x: UInt32 = 0
    var y: UInt32 = 0
    var width: UInt32 = 0
    var height: UInt32 = 0
    var left_edge: UInt32 = 0
    var top_edge: UInt32 = 0
    var composition_mode: UInt8 = 0
}

nonisolated public struct KittyFrameControl {
    var image_id: UInt32 = 0
    var image_number: UInt32 = 0
    var placement_id: UInt32 = 0
    var action: UInt8 = 0
    var frame: UInt32 = 0
    var gap_ms: Int32 = 0
    var current_frame: UInt32 = 0
    var loops: UInt32 = 0
}

nonisolated public struct KittyTransmitDisplay {
    var transmission: KittyTransmission = .init()
    var display: KittyDisplay = .init()
}

nonisolated public struct KittyParameters {
    private enum Value {
        case empty
        case transmission(KittyTransmission)
        case display(KittyDisplay)
        case transmit_display(KittyTransmitDisplay)
        case frame(KittyFrameCommand)
        case composition(KittyFrameComposition)
        case control(KittyFrameControl)
        case deletion(KittyDeleteCommand)
    }
    private var value: Value = .empty
    init() {}

    init(transmission: KittyTransmission) { value = .transmission(transmission) }
    var transmission: KittyTransmission {
        get { if case let .transmission(item) = value { return item }; return .init() }
        set { value = .transmission(newValue) }
    }

    init(display: KittyDisplay) { value = .display(display) }
    var display: KittyDisplay {
        get { if case let .display(item) = value { return item }; return .init() }
        set { value = .display(newValue) }
    }

    init(transmit_display: KittyTransmitDisplay) { value = .transmit_display(transmit_display) }
    var transmit_display: KittyTransmitDisplay {
        get { if case let .transmit_display(item) = value { return item }; return .init() }
        set { value = .transmit_display(newValue) }
    }

    init(frame: KittyFrameCommand) { value = .frame(frame) }
    var frame: KittyFrameCommand {
        get { if case let .frame(item) = value { return item }; return .init() }
        set { value = .frame(newValue) }
    }

    init(composition: KittyFrameComposition) { value = .composition(composition) }
    var composition: KittyFrameComposition {
        get { if case let .composition(item) = value { return item }; return .init() }
        set { value = .composition(newValue) }
    }

    init(control: KittyFrameControl) { value = .control(control) }
    var control: KittyFrameControl {
        get { if case let .control(item) = value { return item }; return .init() }
        set { value = .control(newValue) }
    }

    init(deletion: KittyDeleteCommand) { value = .deletion(deletion) }
    var deletion: KittyDeleteCommand {
        get { if case let .deletion(item) = value { return item }; return .init() }
        set { value = .deletion(newValue) }
    }
}

nonisolated public struct KittyReplyFields {
    var id: UInt32 = 0
    var image_number: UInt32 = 0
    var placement_id: UInt32 = 0
    var frame: UInt32 = 0
}

nonisolated public struct KittyPayload {
    var bytes: UnsafeMutablePointer<UInt8>! = nil
    var count: Int = 0
}

nonisolated public struct APCStorage {
    var bytes: UnsafeMutablePointer<UInt8>! = nil
    var count: Int = 0
    var capacity: Int = 0
    var limit: Int = 0
    var phase: UInt8 = 0
    var truncated: Bool = false
    var kitty: KittyStorage = .init()
}

nonisolated public struct APCUnknown {
    var bytes: UnsafeMutablePointer<UInt8>! = nil
    var count: Int = 0
    var truncated: Bool = false
}

nonisolated public struct APCOptions {
    var unknown_limit: Int = 0
    var kitty_limit: Int = 0
    var kitty_enabled: Bool = false
}

nonisolated public struct KittyImageBufferStorage {
    var bytes: UnsafeMutablePointer<UInt8>! = nil
    var count: Int = 0
    var capacity: Int = 0
}

nonisolated public struct KittyBlitRect {
    var dst_stride: UInt32 = 0
    var dst_height: UInt32 = 0
    var dst_x: UInt32 = 0
    var dst_y: UInt32 = 0
    var src_stride: UInt32 = 0
    var src_x: UInt32 = 0
    var src_y: UInt32 = 0
    var width: UInt32 = 0
    var height: UInt32 = 0
}

nonisolated public struct KittyPlacementKey {
    var reference: UInt64 = 0
    var image: UInt32 = 0
}

nonisolated public struct PlacementRelative {
    var parent: KittyPlacementKey = .init()
    var horizontal_offset: Int32 = 0
    var vertical_offset: Int32 = 0
}

nonisolated public struct PlacementPayload {
    private enum Value {
        case empty
        case pin(UnsafeMutablePointer<TrackedPinSlot>?)
        case relative(PlacementRelative)
    }
    private var value: Value = .empty
    init() {}

    init(pin: UnsafeMutablePointer<TrackedPinSlot>?) { value = .pin(pin) }
    var pin: UnsafeMutablePointer<TrackedPinSlot>! {
        get { if case let .pin(item) = value { return item }; return nil }
        set { value = .pin(newValue) }
    }

    init(relative: PlacementRelative) { value = .relative(relative) }
    var relative: PlacementRelative {
        get { if case let .relative(item) = value { return item }; return .init() }
        set { value = .relative(newValue) }
    }
}

nonisolated public struct PlacementLocation {
    var kind: UInt8 = 0
    var payload: PlacementPayload = .init()
}

nonisolated public struct KittyPlacementRecord {
    var location: PlacementLocation = .init()
    var x_offset: UInt32 = 0
    var y_offset: UInt32 = 0
    var source_x: UInt32 = 0
    var source_y: UInt32 = 0
    var source_width: UInt32 = 0
    var source_height: UInt32 = 0
    var columns: UInt32 = 0
    var rows: UInt32 = 0
    var z: Int32 = 0
}

nonisolated public struct KittyPlacementTable {
    var slots: UnsafeMutablePointer<UInt8>! = nil
    var keys: UnsafeMutablePointer<KittyPlacementKey>! = nil
    var values: UnsafeMutablePointer<KittyPlacementRecord>! = nil
    var capacity: Int = 0
    var count: Int = 0
}

nonisolated public struct KittyPlacementAccess {
    var table: UnsafeMutablePointer<KittyPlacementTable>! = nil
    var images: UnsafeMutablePointer<KittyResidentImages>! = nil
    var pins: UnsafeMutablePointer<TrackedPinStorage>! = nil
    var viewport_slot: UnsafePointer<UnsafeMutablePointer<TrackedPinSlot>?>! = nil
    var next_internal: UnsafeMutablePointer<UInt32>! = nil
    var generation: UnsafeMutablePointer<UInt64>! = nil
    var dirty: UnsafeMutablePointer<Bool>! = nil
}

nonisolated public struct KittyPlacementOffset {
    var horizontal: Int32 = 0
    var vertical: Int32 = 0
}

nonisolated public struct KittyParentRequest {
    var parent: KittyPlacementKey = .init()
    var child: KittyPlacementKey = .init()
    var has_child: Bool = false
}

nonisolated public struct KittyPending {
    var image: KittyResidentImage = .init()
    var payload: KittyImageBufferStorage = .init()
    var display: KittyDisplay = .init()
    var frame: KittyFrameCommand = .init()
    var reply: KittyReplyFields = .init()
    var generation: UInt64 = 0
    var quiet: UInt8 = 0
    var has_display: Bool = false
    var has_frame: Bool = false
}

nonisolated public struct KittyInputPolicy {
    var temporary_directory: UnsafePointer<UInt8>! = nil
    var temporary_length: Int = 0
    var file: Bool = false
    var shared_memory: Bool = false
}

nonisolated public struct KittyError {
    var bytes: UnsafePointer<UInt8>! = nil
    var count: Int = 0
}

nonisolated public struct KittyExecutionRecord {
    var image: UInt32 = 0
    var number: UInt32 = 0
    var action: UInt8 = 0
    var quiet: UInt8 = 0
    var more: Bool = false
}

nonisolated public struct KittyImageVisit {
    var parameters: KittyParameters = .init()
    var payload: KittyPayload = .init()
    var request: KittyExecutionRecord = .init()
    var reply: KittyReplyFields = .init()
    var error: KittyError = .init()
    var move: KittyCursorMove = .init()
    var move_cursor: Bool = false
    var pin_failed: Bool = false
    var send: Bool = false
    var warning: UInt8 = 0
}

nonisolated public struct KittyDisplayState {
    var page_pin: UnsafePointer<TrackedPinSlot>! = nil
    var pin_context: UnsafeMutableRawPointer! = nil
    var cell: KittyExtent = .init()
    var screen: KittyCellGrid = .init()
    var margins: KittyMargins = .init()
    var cursor: KittyPixelOffset = .init()
}

nonisolated public struct KittyDisplayResult {
    var fields: KittyReplyFields = .init()
    var error_bytes: UnsafePointer<UInt8>! = nil
    var error_count: Int = 0
    var move: KittyCursorMove = .init()
    var move_cursor: Bool = false
    var pin_failed: Bool = false
}

nonisolated public struct KittyScrollAnchor {
    var sizing: KittyPlacementSizing = .init()
    var image: KittyExtent = .init()
    var y: UInt32 = 0
    var x: UInt16 = 0
    var action: KittyAnchorAction = .init()
}

nonisolated public struct KittyScrollRegion {
    var delta: Int64 = 0
    var cell: KittyExtent = .init()
    var top: UInt16 = 0
    var bottom: UInt16 = 0
    var left: UInt16 = 0
    var right: UInt16 = 0
    var columns: UInt16 = 0
}

nonisolated public struct KittyPlayback {
    var shown_at: UInt64 = 0
    var current_index: UInt32 = 0
    var current_loop: UInt32 = 0
    var max_loops: UInt32 = 0
    var root_gap_ms: UInt32 = 0
    var state: UInt8 = 0
    var has_time: Bool = false
}

nonisolated public struct KittyStoredFrame {
    var pixels: UnsafeMutablePointer<UInt8>! = nil
    var byte_count: Int = 0
    var gap_ms: UInt32 = 0
}

nonisolated public struct KittyFrameChange {
    var released_bytes: Int = 0
    var changed: Bool = false
}

nonisolated public struct KittyFrameTable {
    var entries: UnsafeMutablePointer<KittyStoredFrame>! = nil
    var count: Int = 0
    var capacity: Int = 0
    var pixel_bytes: Int = 0
}

nonisolated public struct KittyAnimationRecord {
    var frames: KittyFrameTable = .init()
    var playback: KittyPlayback = .init()
}

nonisolated public struct KittyImageStore {
    var table: UnsafeMutablePointer<KittyResidentImages>! = nil
    var budget: UnsafeMutablePointer<ImageBudget>! = nil
    var generation: UnsafeMutablePointer<UInt64>! = nil
    var dirty: UnsafeMutablePointer<Bool>! = nil
    var loading: UnsafeMutablePointer<UnsafeMutablePointer<KittyPending>?>! = nil
    var next_image_id: UnsafeMutablePointer<UInt32>! = nil
    var completion_peak: UnsafeMutablePointer<Int>! = nil
    var placements: KittyPlacementAccess = .init()
}

nonisolated public struct KittyImageUsage {
    var pixels: UInt64 = 0
    var pending: UInt64 = 0
}

nonisolated public struct KittyExtraFrames {
    var first: UnsafeMutablePointer<KittyStoredFrame>! = nil
    var count: UInt32 = 0
}

nonisolated public struct KittyFrameReply {
    var fields: KittyReplyFields = .init()
    var error_bytes: UnsafePointer<UInt8>! = nil
    var error_count: Int = 0
}

nonisolated public struct SessionCellSize {
    var width: UInt32 = 0
    var height: UInt32 = 0
}
