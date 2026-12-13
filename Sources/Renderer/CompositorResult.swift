/// Independent outcomes of a native window pane transaction.
nonisolated struct CompositorResult: OptionSet, Sendable {
    let rawValue: UInt32
    static let repaint = Self(rawValue: 1 << 0)
    static let needsFrame = Self(rawValue: 1 << 1)
    static let geometryMismatch = Self(rawValue: 1 << 2)
    static let failed = Self(rawValue: 1 << 3)
    static let composed = Self(rawValue: 1 << 4)
}
