nonisolated public struct Clipboard: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    init(_ value: UInt32 = 0) { rawValue = value }

    static let standard = Self(0)
    static let selection = Self(1)
    static let primary = Self(2)
}

nonisolated public struct InputMouseState: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    init(_ value: UInt32 = 0) { rawValue = value }

    static let release = Self(0)
    static let press = Self(1)
}

nonisolated public struct InputMouseButton: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    init(_ value: UInt32 = 0) { rawValue = value }

    static let unknown = Self(0)
    static let left = Self(1)
    static let right = Self(2)
    static let middle = Self(3)
    static let four = Self(4)
    static let five = Self(5)
    static let six = Self(6)
    static let seven = Self(7)
    static let eight = Self(8)
    static let nine = Self(9)
    static let ten = Self(10)
    static let eleven = Self(11)
}

nonisolated public struct KeyModifiers: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    init(_ value: UInt32 = 0) { rawValue = value }

    static let `none` = Self(0)
    static let shift = Self(1)
    static let ctrl = Self(2)
    static let alt = Self(4)
    static let `super` = Self(8)
    static let caps = Self(16)
    static let num = Self(32)
    static let shiftRight = Self(64)
    static let ctrlRight = Self(128)
    static let altRight = Self(256)
    static let superRight = Self(512)
}

nonisolated public struct BindingOptions: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    init(_ value: UInt32 = 0) { rawValue = value }

    static let consumed = Self(1)
    static let all = Self(2)
    static let global = Self(4)
    static let performable = Self(8)
}

nonisolated public struct InputAction: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    init(_ value: UInt32 = 0) { rawValue = value }

    static let release = Self(0)
    static let press = Self(1)
    static let `repeat` = Self(2)
}

nonisolated public struct PhysicalKeyCode: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    init(_ value: UInt32 = 0) { rawValue = value }

    static let unidentified = Self(0)
    static let backquote = Self(1)
    static let backslash = Self(2)
    static let bracketLeft = Self(3)
    static let bracketRight = Self(4)
    static let comma = Self(5)
    static let digit0 = Self(6)
    static let digit1 = Self(7)
    static let digit2 = Self(8)
    static let digit3 = Self(9)
    static let digit4 = Self(10)
    static let digit5 = Self(11)
    static let digit6 = Self(12)
    static let digit7 = Self(13)
    static let digit8 = Self(14)
    static let digit9 = Self(15)
    static let equal = Self(16)
    static let intlBackslash = Self(17)
    static let intlRo = Self(18)
    static let intlYen = Self(19)
    static let a = Self(20)
    static let b = Self(21)
    static let c = Self(22)
    static let d = Self(23)
    static let e = Self(24)
    static let f = Self(25)
    static let g = Self(26)
    static let h = Self(27)
    static let i = Self(28)
    static let j = Self(29)
    static let k = Self(30)
    static let l = Self(31)
    static let m = Self(32)
    static let n = Self(33)
    static let o = Self(34)
    static let p = Self(35)
    static let q = Self(36)
    static let r = Self(37)
    static let s = Self(38)
    static let t = Self(39)
    static let u = Self(40)
    static let v = Self(41)
    static let w = Self(42)
    static let x = Self(43)
    static let y = Self(44)
    static let z = Self(45)
    static let minus = Self(46)
    static let period = Self(47)
    static let quote = Self(48)
    static let semicolon = Self(49)
    static let slash = Self(50)
    static let altLeft = Self(51)
    static let altRight = Self(52)
    static let backspace = Self(53)
    static let capsLock = Self(54)
    static let contextMenu = Self(55)
    static let controlLeft = Self(56)
    static let controlRight = Self(57)
    static let enter = Self(58)
    static let metaLeft = Self(59)
    static let metaRight = Self(60)
    static let shiftLeft = Self(61)
    static let shiftRight = Self(62)
    static let space = Self(63)
    static let tab = Self(64)
    static let convert = Self(65)
    static let kanaMode = Self(66)
    static let nonConvert = Self(67)
    static let delete = Self(68)
    static let end = Self(69)
    static let help = Self(70)
    static let home = Self(71)
    static let insert = Self(72)
    static let pageDown = Self(73)
    static let pageUp = Self(74)
    static let arrowDown = Self(75)
    static let arrowLeft = Self(76)
    static let arrowRight = Self(77)
    static let arrowUp = Self(78)
    static let numLock = Self(79)
    static let numpad0 = Self(80)
    static let numpad1 = Self(81)
    static let numpad2 = Self(82)
    static let numpad3 = Self(83)
    static let numpad4 = Self(84)
    static let numpad5 = Self(85)
    static let numpad6 = Self(86)
    static let numpad7 = Self(87)
    static let numpad8 = Self(88)
    static let numpad9 = Self(89)
    static let numpadAdd = Self(90)
    static let numpadBackspace = Self(91)
    static let numpadClear = Self(92)
    static let numpadClearEntry = Self(93)
    static let numpadComma = Self(94)
    static let numpadDecimal = Self(95)
    static let numpadDivide = Self(96)
    static let numpadEnter = Self(97)
    static let numpadEqual = Self(98)
    static let numpadMemoryAdd = Self(99)
    static let numpadMemoryClear = Self(100)
    static let numpadMemoryRecall = Self(101)
    static let numpadMemoryStore = Self(102)
    static let numpadMemorySubtract = Self(103)
    static let numpadMultiply = Self(104)
    static let numpadParenLeft = Self(105)
    static let numpadParenRight = Self(106)
    static let numpadSubtract = Self(107)
    static let numpadSeparator = Self(108)
    static let numpadUp = Self(109)
    static let numpadDown = Self(110)
    static let numpadRight = Self(111)
    static let numpadLeft = Self(112)
    static let numpadBegin = Self(113)
    static let numpadHome = Self(114)
    static let numpadEnd = Self(115)
    static let numpadInsert = Self(116)
    static let numpadDelete = Self(117)
    static let numpadPageUp = Self(118)
    static let numpadPageDown = Self(119)
    static let escape = Self(120)
    static let f1 = Self(121)
    static let f2 = Self(122)
    static let f3 = Self(123)
    static let f4 = Self(124)
    static let f5 = Self(125)
    static let f6 = Self(126)
    static let f7 = Self(127)
    static let f8 = Self(128)
    static let f9 = Self(129)
    static let f10 = Self(130)
    static let f11 = Self(131)
    static let f12 = Self(132)
    static let f13 = Self(133)
    static let f14 = Self(134)
    static let f15 = Self(135)
    static let f16 = Self(136)
    static let f17 = Self(137)
    static let f18 = Self(138)
    static let f19 = Self(139)
    static let f20 = Self(140)
    static let f21 = Self(141)
    static let f22 = Self(142)
    static let f23 = Self(143)
    static let f24 = Self(144)
    static let f25 = Self(145)
    static let fn = Self(146)
    static let fnLock = Self(147)
    static let printScreen = Self(148)
    static let scrollLock = Self(149)
    static let pause = Self(150)
    static let browserBack = Self(151)
    static let browserFavorites = Self(152)
    static let browserForward = Self(153)
    static let browserHome = Self(154)
    static let browserRefresh = Self(155)
    static let browserSearch = Self(156)
    static let browserStop = Self(157)
    static let eject = Self(158)
    static let launchApp1 = Self(159)
    static let launchApp2 = Self(160)
    static let launchMail = Self(161)
    static let mediaPlayPause = Self(162)
    static let mediaSelect = Self(163)
    static let mediaStop = Self(164)
    static let mediaTrackNext = Self(165)
    static let mediaTrackPrevious = Self(166)
    static let power = Self(167)
    static let sleep = Self(168)
    static let audioVolumeDown = Self(169)
    static let audioVolumeMute = Self(170)
    static let audioVolumeUp = Self(171)
    static let wakeUp = Self(172)
    static let copy = Self(173)
    static let cut = Self(174)
    static let paste = Self(175)
}

nonisolated public struct InputTriggerTag: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    init(_ value: UInt32 = 0) { rawValue = value }

    static let physical = Self(0)
    static let unicode = Self(1)
    static let catchAll = Self(2)
}

nonisolated public struct KeyboardFlagStack {
    var flags: InlineArray<8, UInt8> = .init(repeating: 0)
    var index: UInt8 = 0
}

nonisolated public struct InputKey {
    var action: InputAction = .init()
    var mods: KeyModifiers = .init()
    var consumed_mods: KeyModifiers = .init()
    var physical_key: PhysicalKeyCode = .init()
    var text: UnsafePointer<CChar>! = nil
    var unshifted_codepoint: UInt32 = 0
    var composing: Bool = false
}

/// The trigger tag distinguishes a physical key ID from a Unicode scalar.
/// Both participate in binding lookup using the same numeric field.
nonisolated public struct TriggerKeyValue: Hashable, Sendable {
    let code: UInt32
    init(physical: PhysicalKeyCode) { code = physical.rawValue }
    init(unicode: UInt32 = 0) { code = unicode }
    var physical: PhysicalKeyCode { .init(code) }
}

nonisolated public struct KeyTrigger: Hashable, Sendable {
    var tag: InputTriggerTag = .init()
    var key: TriggerKeyValue = .init()
    var mods: KeyModifiers = .init()
}

nonisolated public struct PointerReport {
    var y: Float = 0
    var button: Int32 = 0
    var action: UInt8 = 0
    var tracking: UInt8 = 0
    var format: UInt8 = 0
}

nonisolated public struct KeyRemaps {
    var sources: UnsafePointer<UInt16>! = nil
    var targets: UnsafePointer<UInt16>! = nil
    var count: Int = 0
}
