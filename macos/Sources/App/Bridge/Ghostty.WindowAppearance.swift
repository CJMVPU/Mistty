import GhosttyKit

/// The config owns the authored form so an explicit radius survives a CLI round trip.
nonisolated struct WindowBackgroundBlur: Equatable, Sendable {
    let rawValue: Int16
    static let disabled = Self(rawValue: Int16(GHOSTTY_BLUR_DISABLED))
    static let standard = Self(rawValue: Int16(GHOSTTY_BLUR_DEFAULT_RADIUS))
    static let macosGlassRegular = Self(rawValue: Int16(GHOSTTY_BLUR_GLASS_REGULAR))
    static let macosGlassClear = Self(rawValue: Int16(GHOSTTY_BLUR_GLASS_CLEAR))
    static func radius(_ value: UInt8) -> Self { Self(rawValue: Int16(value)) }

    static let editorModes = [disabled, standard, macosGlassRegular, macosGlassClear].map(\.text)

    var text: String {
        switch self {
        case .disabled: "false"
        case .standard: "true"
        case .macosGlassRegular: "macos-glass-regular"
        case .macosGlassClear: "macos-glass-clear"
        default: String(rawValue)
        }
    }

    /// Windows use the system default radius for true and disable a zero radius.
    var effective: Self {
        switch self {
        case .standard: .radius(20)
        case .radius(0): .disabled
        default: self
        }
    }

    var isEnabled: Bool { effective != .disabled }
    var isGlassStyle: Bool { self == .macosGlassRegular || self == .macosGlassClear }
    var radius: Int? {
        let value = effective.rawValue
        return value > 0 ? Int(value) : nil
    }

    static func parse(_ bytes: UnsafeBufferPointer<UInt8>?) -> Self? {
        guard let bytes else { return .standard }
        let text = String(validating: bytes, as: UTF8.self)
        if let flag = WindowAppearance.boolean(text) { return flag ? .standard : .disabled }
        if text == macosGlassRegular.text { return .macosGlassRegular }
        if text == macosGlassClear.text { return .macosGlassClear }
        guard let number = ConfigurationText.unsignedInteger(bytes, allowPrefix: true),
              let radius = UInt8(exactly: number) else { return nil }
        return .radius(radius)
    }
}

nonisolated enum WindowAppearance {
    static func boolean(_ text: String?) -> Bool? {
        switch text {
        case "1", "t", "T", "true": true
        case "0", "f", "F", "false": false
        default: nil
        }
    }

    static func decoration(_ bytes: UnsafeBufferPointer<UInt8>?) -> ghostty_window_decoration_e? {
        guard let bytes else { return GHOSTTY_WINDOW_DECORATION_AUTO }
        let text = String(validating: bytes, as: UTF8.self)
        if let flag = boolean(text) { return flag ? GHOSTTY_WINDOW_DECORATION_AUTO : GHOSTTY_WINDOW_DECORATION_NONE }
        switch text {
        case "auto": return GHOSTTY_WINDOW_DECORATION_AUTO
        case "none": return GHOSTTY_WINDOW_DECORATION_NONE
        case "client": return GHOSTTY_WINDOW_DECORATION_CLIENT
        case "server": return GHOSTTY_WINDOW_DECORATION_SERVER
        default: return nil
        }
    }

    static func paddingText(_ first: UInt32, _ second: UInt32) -> String {
        first == second ? String(first) : "\(first),\(second)"
    }

    static func padding(_ bytes: UnsafeBufferPointer<UInt8>) -> (UInt32, UInt32)? {
        func dimension(_ field: Slice<UnsafeBufferPointer<UInt8>>) -> UInt32? {
            var trimmed = field
            while trimmed.first == 32 || trimmed.first == 9 { trimmed = trimmed.dropFirst() }
            while trimmed.last == 32 || trimmed.last == 9 { trimmed = trimmed.dropLast() }
            return ConfigurationText.unsignedInteger(trimmed)
        }
        let fields = bytes.split(separator: 44, maxSplits: 1, omittingEmptySubsequences: false)
        guard let first = dimension(fields[0]) else { return nil }
        if fields.count == 1 { return (first, first) }
        guard let second = dimension(fields[1]) else { return nil }
        return (first, second)
    }
}

nonisolated func windowBlurUsesGlass(_ value: Int16) -> Bool { WindowBackgroundBlur(rawValue: value).isGlassStyle }
