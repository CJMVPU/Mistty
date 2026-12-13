nonisolated extension TerminalGlyphCache {
    static func borrow(_ raw: UnsafeRawPointer) -> TerminalGlyphCache {
        Unmanaged<Self>.fromOpaque(raw).takeUnretainedValue()
    }
}
