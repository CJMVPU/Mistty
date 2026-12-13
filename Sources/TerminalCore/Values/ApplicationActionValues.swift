nonisolated public struct TargetTag: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    init(_ value: UInt32 = 0) { rawValue = value }

    static let app = Self(0)
    static let surface = Self(1)
}

nonisolated public struct ActionSplitDirection: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    init(_ value: UInt32 = 0) { rawValue = value }

    static let right = Self(0)
    static let down = Self(1)
    static let left = Self(2)
    static let up = Self(3)
}

nonisolated public struct ActionGotoSplit: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    init(_ value: UInt32 = 0) { rawValue = value }

    static let previous = Self(0)
    static let next = Self(1)
    static let up = Self(2)
    static let left = Self(3)
    static let down = Self(4)
    static let right = Self(5)
}

nonisolated public struct ActionGotoWindow: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    init(_ value: UInt32 = 0) { rawValue = value }

    static let previous = Self(0)
    static let next = Self(1)
}

nonisolated public struct ActionResizeSplitDirection: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    init(_ value: UInt32 = 0) { rawValue = value }

    static let up = Self(0)
    static let down = Self(1)
    static let left = Self(2)
    static let right = Self(3)
}

nonisolated public struct ActionGotoTab: RawRepresentable, Hashable, Sendable {
    public let rawValue: Int32
    public init(rawValue: Int32) { self.rawValue = rawValue }
    init(_ value: Int32 = 0) { rawValue = value }

    static let previous = Self(-1)
    static let next = Self(-2)
    static let last = Self(-3)
}

nonisolated public struct ActionFloatWindow: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    init(_ value: UInt32 = 0) { rawValue = value }

    static let on = Self(0)
    static let off = Self(1)
    static let toggle = Self(2)
}

nonisolated public struct ActionSecureInput: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    init(_ value: UInt32 = 0) { rawValue = value }

    static let on = Self(0)
    static let off = Self(1)
    static let toggle = Self(2)
}

nonisolated public struct ActionPromptTitle: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    init(_ value: UInt32 = 0) { rawValue = value }

    static let surface = Self(0)
    static let tab = Self(1)
}

nonisolated public struct ActionOpenConfig: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    init(_ value: UInt32 = 0) { rawValue = value }

    static let osOpen = Self(0)
    static let newWindow = Self(1)
}

nonisolated public struct ActionMouseShape: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    init(_ value: UInt32 = 0) { rawValue = value }

    static let `default` = Self(0)
    static let contextMenu = Self(1)
    static let help = Self(2)
    static let pointer = Self(3)
    static let progress = Self(4)
    static let wait = Self(5)
    static let cell = Self(6)
    static let crosshair = Self(7)
    static let text = Self(8)
    static let verticalText = Self(9)
    static let alias = Self(10)
    static let copy = Self(11)
    static let move = Self(12)
    static let noDrop = Self(13)
    static let notAllowed = Self(14)
    static let grab = Self(15)
    static let grabbing = Self(16)
    static let allScroll = Self(17)
    static let colResize = Self(18)
    static let rowResize = Self(19)
    static let nResize = Self(20)
    static let eResize = Self(21)
    static let sResize = Self(22)
    static let wResize = Self(23)
    static let neResize = Self(24)
    static let nwResize = Self(25)
    static let seResize = Self(26)
    static let swResize = Self(27)
    static let ewResize = Self(28)
    static let nsResize = Self(29)
    static let neswResize = Self(30)
    static let nwseResize = Self(31)
    static let zoomIn = Self(32)
    static let zoomOut = Self(33)
}

nonisolated public struct ActionRendererHealth: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    init(_ value: UInt32 = 0) { rawValue = value }

    static let healthy = Self(0)
    static let unhealthy = Self(1)
}

nonisolated public struct ActionColorKind: RawRepresentable, Hashable, Sendable {
    public let rawValue: Int32
    public init(rawValue: Int32) { self.rawValue = rawValue }
    init(_ value: Int32 = 0) { rawValue = value }

    static let foreground = Self(-1)
    static let background = Self(-2)
    static let cursor = Self(-3)
}

nonisolated public struct ActionCloseTabMode: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    init(_ value: UInt32 = 0) { rawValue = value }

    static let this = Self(0)
    static let other = Self(1)
    static let right = Self(2)
}

nonisolated public struct ActionProgressReportState: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    init(_ value: UInt32 = 0) { rawValue = value }

    static let remove = Self(0)
    static let set = Self(1)
    static let error = Self(2)
    static let indeterminate = Self(3)
    static let pause = Self(4)
}

nonisolated public struct ActionKind: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    init(_ value: UInt32 = 0) { rawValue = value }

    static let quit = Self(0)
    static let newWindow = Self(1)
    static let newTab = Self(2)
    static let closeTab = Self(3)
    static let newSplit = Self(4)
    static let closeAllWindows = Self(5)
    static let toggleMaximize = Self(6)
    static let toggleQuickTerminal = Self(7)
    static let toggleCommandPalette = Self(8)
    static let toggleVisibility = Self(9)
    static let toggleBackgroundOpacity = Self(10)
    static let moveTab = Self(11)
    static let gotoTab = Self(12)
    static let gotoSplit = Self(13)
    static let gotoWindow = Self(14)
    static let resizeSplit = Self(15)
    static let equalizeSplits = Self(16)
    static let toggleSplitZoom = Self(17)
    static let presentTerminal = Self(18)
    static let resetWindowSize = Self(19)
    static let scrollbar = Self(20)
    static let render = Self(21)
    static let desktopNotification = Self(22)
    static let setTitle = Self(23)
    static let setTabTitle = Self(24)
    static let setWindowTitle = Self(25)
    static let promptTitle = Self(26)
    static let pwd = Self(27)
    static let rendererHealth = Self(28)
    static let openConfig = Self(29)
    static let floatWindow = Self(30)
    static let secureInput = Self(31)
    static let colorChange = Self(32)
    static let closeWindow = Self(33)
    static let ringBell = Self(34)
    static let undo = Self(35)
    static let redo = Self(36)
    static let checkForUpdates = Self(37)
    static let progressReport = Self(38)
    static let showOnScreenKeyboard = Self(39)
    static let commandFinished = Self(40)
    static let copyTitleToClipboard = Self(41)
    static let moveTabToNewWindow = Self(42)
}

nonisolated public struct AppEventKind: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    init(_ value: UInt32 = 0) { rawValue = value }

    static let openConfig = Self(0)
    static let newWindow = Self(1)
    static let close = Self(2)
    static let quit = Self(3)
    static let bell = Self(4)
    static let titleReport = Self(5)
    static let mouseShape = Self(6)
    static let progress = Self(7)
    static let notice = Self(8)
    static let color = Self(9)
}

nonisolated public struct ActionDestination {
    var surface: UnsafeMutableRawPointer! = nil
}

nonisolated public struct ApplicationActionTarget {
    var tag: TargetTag = .init()
    var target: ActionDestination = .init()
    var surface_userdata: UnsafeMutableRawPointer! = nil
}

nonisolated public struct ActionResizeSplit {
    var amount: UInt16 = 0
    var direction: ActionResizeSplitDirection = .init()
}

nonisolated public struct ActionMoveTab {
    var amount: Int = 0
}

nonisolated public struct ActionDesktopNotification {
    var title: UnsafePointer<CChar>! = nil
    var body: UnsafePointer<CChar>! = nil
}

nonisolated public struct ActionSetTitle {
    var title: UnsafePointer<CChar>! = nil
}

nonisolated public struct ActionPwd {
    var pwd: UnsafePointer<CChar>! = nil
}

nonisolated public struct ActionColorChange {
    var kind: ActionColorKind = .init()
    var r: UInt8 = 0
    var g: UInt8 = 0
    var b: UInt8 = 0
}

nonisolated public struct ActionProgressReport {
    var state: ActionProgressReportState = .init()
    var progress: Int8 = 0
}

nonisolated public struct ActionCommandFinished {
    var exit_code: Int16 = 0
    var duration: UInt64 = 0
}

nonisolated public struct ActionScrollbar {
    var total: UInt64 = 0
    var offset: UInt64 = 0
    var len: UInt64 = 0
}

nonisolated public struct ActionPayload {
    private enum Value {
        case empty
        case new_split(ActionSplitDirection)
        case move_tab(ActionMoveTab)
        case goto_tab(ActionGotoTab)
        case goto_split(ActionGotoSplit)
        case goto_window(ActionGotoWindow)
        case resize_split(ActionResizeSplit)
        case scrollbar(ActionScrollbar)
        case desktop_notification(ActionDesktopNotification)
        case set_title(ActionSetTitle)
        case set_tab_title(ActionSetTitle)
        case prompt_title(ActionPromptTitle)
        case pwd(ActionPwd)
        case renderer_health(ActionRendererHealth)
        case float_window(ActionFloatWindow)
        case secure_input(ActionSecureInput)
        case color_change(ActionColorChange)
        case close_tab_mode(ActionCloseTabMode)
        case progress_report(ActionProgressReport)
        case command_finished(ActionCommandFinished)
        case open_config(ActionOpenConfig)
    }
    private var value: Value = .empty
    init() {}

    init(new_split: ActionSplitDirection) { value = .new_split(new_split) }
    var new_split: ActionSplitDirection {
        get { if case let .new_split(item) = value { return item }; return .init() }
        set { value = .new_split(newValue) }
    }

    init(move_tab: ActionMoveTab) { value = .move_tab(move_tab) }
    var move_tab: ActionMoveTab {
        get { if case let .move_tab(item) = value { return item }; return .init() }
        set { value = .move_tab(newValue) }
    }

    init(goto_tab: ActionGotoTab) { value = .goto_tab(goto_tab) }
    var goto_tab: ActionGotoTab {
        get { if case let .goto_tab(item) = value { return item }; return .init() }
        set { value = .goto_tab(newValue) }
    }

    init(goto_split: ActionGotoSplit) { value = .goto_split(goto_split) }
    var goto_split: ActionGotoSplit {
        get { if case let .goto_split(item) = value { return item }; return .init() }
        set { value = .goto_split(newValue) }
    }

    init(goto_window: ActionGotoWindow) { value = .goto_window(goto_window) }
    var goto_window: ActionGotoWindow {
        get { if case let .goto_window(item) = value { return item }; return .init() }
        set { value = .goto_window(newValue) }
    }

    init(resize_split: ActionResizeSplit) { value = .resize_split(resize_split) }
    var resize_split: ActionResizeSplit {
        get { if case let .resize_split(item) = value { return item }; return .init() }
        set { value = .resize_split(newValue) }
    }

    init(scrollbar: ActionScrollbar) { value = .scrollbar(scrollbar) }
    var scrollbar: ActionScrollbar {
        get { if case let .scrollbar(item) = value { return item }; return .init() }
        set { value = .scrollbar(newValue) }
    }

    init(desktop_notification: ActionDesktopNotification) { value = .desktop_notification(desktop_notification) }
    var desktop_notification: ActionDesktopNotification {
        get { if case let .desktop_notification(item) = value { return item }; return .init() }
        set { value = .desktop_notification(newValue) }
    }

    init(set_title: ActionSetTitle) { value = .set_title(set_title) }
    var set_title: ActionSetTitle {
        get { if case let .set_title(item) = value { return item }; return .init() }
        set { value = .set_title(newValue) }
    }

    init(set_tab_title: ActionSetTitle) { value = .set_tab_title(set_tab_title) }
    var set_tab_title: ActionSetTitle {
        get { if case let .set_tab_title(item) = value { return item }; return .init() }
        set { value = .set_tab_title(newValue) }
    }

    init(prompt_title: ActionPromptTitle) { value = .prompt_title(prompt_title) }
    var prompt_title: ActionPromptTitle {
        get { if case let .prompt_title(item) = value { return item }; return .init() }
        set { value = .prompt_title(newValue) }
    }

    init(pwd: ActionPwd) { value = .pwd(pwd) }
    var pwd: ActionPwd {
        get { if case let .pwd(item) = value { return item }; return .init() }
        set { value = .pwd(newValue) }
    }

    init(renderer_health: ActionRendererHealth) { value = .renderer_health(renderer_health) }
    var renderer_health: ActionRendererHealth {
        get { if case let .renderer_health(item) = value { return item }; return .init() }
        set { value = .renderer_health(newValue) }
    }

    init(float_window: ActionFloatWindow) { value = .float_window(float_window) }
    var float_window: ActionFloatWindow {
        get { if case let .float_window(item) = value { return item }; return .init() }
        set { value = .float_window(newValue) }
    }

    init(secure_input: ActionSecureInput) { value = .secure_input(secure_input) }
    var secure_input: ActionSecureInput {
        get { if case let .secure_input(item) = value { return item }; return .init() }
        set { value = .secure_input(newValue) }
    }

    init(color_change: ActionColorChange) { value = .color_change(color_change) }
    var color_change: ActionColorChange {
        get { if case let .color_change(item) = value { return item }; return .init() }
        set { value = .color_change(newValue) }
    }

    init(close_tab_mode: ActionCloseTabMode) { value = .close_tab_mode(close_tab_mode) }
    var close_tab_mode: ActionCloseTabMode {
        get { if case let .close_tab_mode(item) = value { return item }; return .init() }
        set { value = .close_tab_mode(newValue) }
    }

    init(progress_report: ActionProgressReport) { value = .progress_report(progress_report) }
    var progress_report: ActionProgressReport {
        get { if case let .progress_report(item) = value { return item }; return .init() }
        set { value = .progress_report(newValue) }
    }

    init(command_finished: ActionCommandFinished) { value = .command_finished(command_finished) }
    var command_finished: ActionCommandFinished {
        get { if case let .command_finished(item) = value { return item }; return .init() }
        set { value = .command_finished(newValue) }
    }

    init(open_config: ActionOpenConfig) { value = .open_config(open_config) }
    var open_config: ActionOpenConfig {
        get { if case let .open_config(item) = value { return item }; return .init() }
        set { value = .open_config(newValue) }
    }
}

nonisolated public struct ApplicationAction {
    var tag: ActionKind = .init()
    var action: ActionPayload = .init()
}

nonisolated public struct AppEventDetail {
    private enum Value {
        case empty
        case shape(ActionMouseShape)
        case progress(ActionProgressReport)
        case notice(UnsafeMutableRawPointer?)
        case color(ActionColorChange)
    }
    private var value: Value = .empty
    init() {}

    init(shape: ActionMouseShape) { value = .shape(shape) }
    var shape: ActionMouseShape {
        get { if case let .shape(item) = value { return item }; return .init() }
        set { value = .shape(newValue) }
    }

    init(progress: ActionProgressReport) { value = .progress(progress) }
    var progress: ActionProgressReport {
        get { if case let .progress(item) = value { return item }; return .init() }
        set { value = .progress(newValue) }
    }

    init(notice: UnsafeMutableRawPointer?) { value = .notice(notice) }
    var notice: UnsafeMutableRawPointer! {
        get { if case let .notice(item) = value { return item }; return nil }
        set { value = .notice(newValue) }
    }

    init(color: ActionColorChange) { value = .color(color) }
    var color: ActionColorChange {
        get { if case let .color(item) = value { return item }; return .init() }
        set { value = .color(newValue) }
    }
}

nonisolated public struct AppEvent {
    var session_id: UInt64 = 0
    var kind: AppEventKind = .init()
    var detail: AppEventDetail = .init()
}
