nonisolated public struct Clipboard: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    init(_ value: UInt32 = 0) { rawValue = value }

    static let standard = Self(0)
    static let selection = Self(1)
    static let primary = Self(2)
}

nonisolated public struct KeyModifiers: OptionSet, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    init(_ value: UInt32 = 0) { rawValue = value }

    static let `none`: Self = []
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

nonisolated public struct BindingOptions: OptionSet, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    init(_ value: UInt32 = 0) { rawValue = value }

    static let consumed = Self(1)
    static let all = Self(2)
    static let global = Self(4)
    static let performable = Self(8)
}

nonisolated enum InputAction: String, CaseIterable, Sendable {
    case release, press, `repeat`

    var encoded: UInt8 {
        switch self {
        case .release: 0
        case .press: 1
        case .repeat: 2
        }
    }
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

nonisolated struct InputKey: Sendable {
    var action: InputAction = .release
    var mods: KeyModifiers = .init()
    var consumed_mods: KeyModifiers = .init()
    var physicalKey: PhysicalKey?
    var text: String?
    var unshifted_codepoint: UInt32 = 0
    var composing: Bool = false

    var protocolID: UInt32 { physicalKey?.protocolID ?? 0 }

    func withText<Result>(_ body: (UnsafeBufferPointer<UInt8>) -> Result) -> Result {
        guard var text else { return body(.init(start: nil, count: 0)) }
        return text.withUTF8(body)
    }
}

/// The trigger tag distinguishes a physical key ID from a Unicode scalar.
/// Both participate in binding lookup using the same numeric field.
nonisolated public struct TriggerKeyValue: Hashable, Sendable {
    let code: UInt32
    init(physical: PhysicalKey) { code = physical.protocolID }
    init(protocolID: UInt32) { code = protocolID }
    init(unicode: UInt32 = 0) { code = unicode }
    var physical: PhysicalKey? { PhysicalKey(protocolID: code) }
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
