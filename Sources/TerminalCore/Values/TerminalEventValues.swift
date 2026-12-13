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

nonisolated public struct ActionColorKind: RawRepresentable, Hashable, Sendable {
    public let rawValue: Int32
    public init(rawValue: Int32) { self.rawValue = rawValue }
    init(_ value: Int32 = 0) { rawValue = value }

    static let foreground = Self(-1)
    static let background = Self(-2)
    static let cursor = Self(-3)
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
