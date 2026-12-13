nonisolated enum TerminalLimits {
    static let apcInactive: Int32 = 0
    static let apcIdentify: Int32 = 1
    static let apcIgnore: Int32 = 2
    static let apcKitty: Int32 = 3
    static let apcUnknown: Int32 = 4
    static let kittyOk: Int32 = 0
    static let kittyInvalidCharacter: Int32 = 1
    static let kittyOverflow: Int32 = 2
    static let kittyInvalidFormat: Int32 = 3
    static let kittyInvalidData: Int32 = 4
    static let kittyOutOfMemory: Int32 = 5
    static let kittyImageLimit: Int32 = 419430400
    static let kittyImageDimension: Int32 = 10000
    static let pixelGray: Int32 = 1
    static let pixelGrayAlpha: Int32 = 2
    static let pixelRGB: Int32 = 3
    static let pixelRGBA: Int32 = 4
    static let pixelBgr: Int32 = 5
    static let pixelBgra: Int32 = 6
    static let placementDepth: Int32 = 8
    static let placementRoot: Int32 = 0
    static let placementVirtual: Int32 = 1
    static let placementRelative: Int32 = 2
    static let placementMissing: Int32 = 3
    static let parentFound: Int32 = 0
    static let parentMissingPlacement: Int32 = 1
    static let parentSelf: Int32 = 2
    static let parentCycle: Int32 = 3
    static let parentTooDeep: Int32 = 4
    static let parentMissingAncestor: Int32 = 5
    static let parentMissingImage: Int32 = 6
    static let blurGlassRegular: Int32 = -1
    static let blurGlassClear: Int32 = -2
    static let blurDisabled: Int32 = -3
    static let blurDefaultRadius: Int32 = -4
    static let rowCellForeground: Int32 = 16777216
    static let rowCellBackground: Int32 = 33554432
    static let rowDefault: Int32 = 50331648
    static let renderCursorBlock: Int = 0
    static let renderCursorHollow: Int = 1
    static let renderCursorBar: Int = 2
    static let renderCursorUnderline: Int = 3
    static let renderCursorLock: Int = 4
    static let renderCursorHidden: Int = 255
    static let renderImageKeep: Int32 = 0
    static let renderImageRemove: Int32 = 1
    static let renderImageNoMemory: Int32 = 2
    static let renderImageUploadFailed: Int32 = 3
    static let oscMaxAllocatingBytes: Int32 = 8388608
}

public typealias DeviceControlResize = (UnsafeMutableRawPointer?, UnsafeMutablePointer<DeviceControlStorage>?, Int) -> Bool

nonisolated public struct DeviceControlStorage {
    var bytes: UnsafeMutablePointer<UInt8>! = nil
    var count: Int = 0
    var capacity: Int = 0
    var line_start: Int = 0
    var limit: Int = 0
    var status: (UInt8, UInt8) = (0, 0)
    var phase: UInt8 = 0
    var accepts_literal: Bool = false
    var literal_stop: UInt16 = 0
}

nonisolated public struct DCSIntro {
    var intermediates: UnsafePointer<UInt8>! = nil
    var params: UnsafePointer<UInt16>! = nil
    var intermediate_count: Int = 0
    var param_count: Int = 0
    var final_byte: UInt8 = 0
}

nonisolated public struct ControlByteRange {
    var start: Int = 0
    var length: Int = 0
}

nonisolated public struct DeviceControlEvent {
    var id: UInt = 0
    var pane: UInt = 0
    var first: ControlByteRange = .init()
    var second: ControlByteRange = .init()
    var third: ControlByteRange = .init()
    var kind: UInt8 = 0
}

nonisolated public struct VTHeader {
    var parameters: UInt64 = 0
    var slots: InlineArray<24, UInt16> = .init(repeating: 0)
    var intermediates: InlineArray<4, UInt8> = .init(repeating: 0)
    var intermediate_count: UInt8 = 0
    var state: UInt8 = 0
}

nonisolated public struct VTToken {
    var start: Int = 0
    var command: UInt64 = 0
    var rendition: InlineArray<24, UInt32> = .init(repeating: 0)
    var transition: UInt16 = 0
    var rendition_count: UInt8 = 0
    var short_count: UInt8 = 0
    var string_kind: UInt8 = 0
    var terminator_length: UInt8 = 0
    var control_effect: UInt8 = 0
    var string_start: Bool = false
}

nonisolated public struct VTShortCommand {
    var command: UInt64 = 0
    var rendition: UInt32 = 0
    var parameter: UInt16 = 0
    var prefix: UInt8 = 0
    var final_byte: UInt8 = 0
}

nonisolated public struct VTTextRange {
    var start: UInt16 = 0
    var end: UInt16 = 0
}

nonisolated public struct VTItemPayload {
    private enum Value {
        case empty
        case command(VTShortCommand)
        case text(VTTextRange)
    }
    private var value: Value = .empty
    init() {}

    init(command: VTShortCommand) { value = .command(command) }
    var command: VTShortCommand {
        get { if case let .command(item) = value { return item }; return .init() }
        set { value = .command(newValue) }
    }

    init(text: VTTextRange) { value = .text(text) }
    var text: VTTextRange {
        get { if case let .text(item) = value { return item }; return .init() }
        set { value = .text(newValue) }
    }
}

nonisolated public struct VTBatchItem {
    var value: VTItemPayload = .init()
    var printable: Bool = false
}

nonisolated public struct OSCMetadata {
    var buffers: UnsafeMutablePointer<TerminalBuffers>! = nil
    var explicit_title: UnsafeMutablePointer<Bool>! = nil
    var context: UnsafeMutableRawPointer! = nil
    var notify: (@convention(c) (UnsafeMutableRawPointer?, UInt8, UnsafePointer<UInt8>?, Int) -> Void)! = nil
}

nonisolated public struct ScalarPrintScreen {
    var context: UnsafeMutableRawPointer! = nil
    var cursor: UnsafeMutablePointer<ActiveCursorStorage>! = nil
    var scroll: UnsafeMutablePointer<TerminalScrollFields>! = nil
    var charset: UnsafeMutablePointer<UInt16>! = nil
    var terminal_revision: UnsafeMutablePointer<UInt64>! = nil
    var screen_revision: UnsafeMutablePointer<UInt64>! = nil
    var failure: UnsafeMutablePointer<UInt8>! = nil
    var last_scalar: UInt32 = 0
    var columns: UInt16 = 0
    var left: UInt16 = 0
    var right: UInt16 = 0
    var wrap: Bool = false
    var insert: Bool = false
    var cluster: Bool = false
    var main_display: Bool = false
}

nonisolated public struct ScalarPrintOperations {
    var access: UnsafePointer<ActiveCursorAccess>! = nil
    var link_error: (@convention(c) (UnsafeMutableRawPointer?, UInt8) -> Void)! = nil
    var invalid_combining: (@convention(c) () -> Void)! = nil
}

nonisolated public struct OSCCallbacks {
    var warn: (@convention(c) (UInt8, UnsafePointer<UInt8>?, Int, Int) -> Void)! = nil
    var debug_iterm: Bool = false
}

nonisolated public struct OSCColorStorage {
    var heap: UnsafeMutablePointer<UInt64>! = nil
    var count: Int = 0
    var capacity: Int = 0
    var local: InlineArray<4, UInt64> = .init(repeating: 0)
}

nonisolated public struct OSCRawColorSink {
    var context: UnsafeMutableRawPointer! = nil
    var append: (@convention(c) (UnsafeMutableRawPointer?, UInt64) -> Bool)! = nil
}

nonisolated public struct OSCStorage {
    var heap: UnsafeMutablePointer<UInt8>! = nil
    var count: Int = 0
    var capacity: Int = 0
    var limit: UInt = 0
    var max_allocating_bytes: UInt = 0
    var selector: UInt16 = 0
    var capturing: Bool = false
    var fixed: InlineArray<2048, UInt8> = .init(repeating: 0)
    var native_colors: Bool = false
    var colors: OSCColorStorage = .init()
}
