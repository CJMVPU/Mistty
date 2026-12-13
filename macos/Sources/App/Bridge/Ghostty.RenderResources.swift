import GhosttyKit
import MachO

nonisolated enum RenderResources {
    /// These two sections are linked from the pinned font files. Both fonts
    /// live for the lifetime of the process, including when settings reload.
    static func fonts() -> ghostty_font_resources_s {
        let image = #dsohandle.assumingMemoryBound(to: mach_header_64.self)
        var size: UInt = 0, symbolSize: UInt = 0
        guard let face = getsectiondata(image, "__TEXT", "__cg_defaultfont", &size),
              let symbols = getsectiondata(image, "__TEXT", "__cg_symbolfont", &symbolSize) else {
            preconditionFailure("Missing terminal fonts")
        }
        let ranges: [ghostty_font_range_s] = [
            .init(first: 0x2500, last: 0x256c),
            .init(first: 0x256d, last: 0x2570),
            .init(first: 0x2571, last: 0x257f),
            .init(first: 0x2580, last: 0x259f),
            .init(first: 0x25e2, last: 0x25e5),
            .init(first: 0x25f8, last: 0x25fa),
            .init(first: 0x25ff, last: 0x25ff),
            .init(first: 0x2800, last: 0x28ff),
            .init(first: 0xe0b0, last: 0xe0b8),
            .init(first: 0xe0b9, last: 0xe0b9),
            .init(first: 0xe0ba, last: 0xe0ba),
            .init(first: 0xe0bb, last: 0xe0bb),
            .init(first: 0xe0bc, last: 0xe0bc),
            .init(first: 0xe0bd, last: 0xe0bd),
            .init(first: 0xe0be, last: 0xe0be),
            .init(first: 0xe0bf, last: 0xe0bf),
            .init(first: 0xe0d2, last: 0xe0d2),
            .init(first: 0xe0d4, last: 0xe0d4),
            .init(first: 0xf5d0, last: 0xf60d),
            .init(first: 0x1cc1b, last: 0x1cc1e),
            .init(first: 0x1cc21, last: 0x1cc2f),
            .init(first: 0x1cc30, last: 0x1cc3f),
            .init(first: 0x1cd00, last: 0x1cde5),
            .init(first: 0x1ce00, last: 0x1ce00),
            .init(first: 0x1ce01, last: 0x1ce01),
            .init(first: 0x1ce0b, last: 0x1ce0b),
            .init(first: 0x1ce0c, last: 0x1ce0c),
            .init(first: 0x1ce16, last: 0x1ce19),
            .init(first: 0x1ce51, last: 0x1ce8f),
            .init(first: 0x1ce90, last: 0x1ceaf),
            .init(first: 0x1fb00, last: 0x1fb3b),
            .init(first: 0x1fb3c, last: 0x1fb67),
            .init(first: 0x1fb68, last: 0x1fb6f),
            .init(first: 0x1fb70, last: 0x1fb75),
            .init(first: 0x1fb76, last: 0x1fb7b),
            .init(first: 0x1fb7c, last: 0x1fb97),
            .init(first: 0x1fb98, last: 0x1fb98),
            .init(first: 0x1fb99, last: 0x1fb99),
            .init(first: 0x1fb9a, last: 0x1fb9f),
            .init(first: 0x1fba0, last: 0x1fbae),
            .init(first: 0x1fbaf, last: 0x1fbaf),
            .init(first: 0x1fbbd, last: 0x1fbbd),
            .init(first: 0x1fbbe, last: 0x1fbbe),
            .init(first: 0x1fbbf, last: 0x1fbbf),
            .init(first: 0x1fbce, last: 0x1fbce),
            .init(first: 0x1fbcf, last: 0x1fbcf),
            .init(first: 0x1fbd0, last: 0x1fbdf),
            .init(first: 0x1fbe0, last: 0x1fbef),
        ]
        let buffer = UnsafeMutablePointer<ghostty_font_range_s>.allocate(capacity: ranges.count)
        buffer.initialize(from: ranges, count: ranges.count)
        return .init(bundled: UnsafePointer(face), symbols: UnsafePointer(symbols), bundled_len: Int(size),
                     symbols_len: Int(symbolSize), sprites: UnsafePointer(buffer), sprite_count: ranges.count)
    }

}
