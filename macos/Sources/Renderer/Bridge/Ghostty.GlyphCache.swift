import GhosttyKit

typealias RenderGlyphKey = ghostty_render_glyph_key_s
typealias CachedGlyph = ghostty_render_glyph_s

nonisolated extension TerminalGlyphCache {
    static func borrow(_ raw: UnsafeRawPointer) -> TerminalGlyphCache {
        Unmanaged<Self>.fromOpaque(raw).takeUnretainedValue()
    }
}
