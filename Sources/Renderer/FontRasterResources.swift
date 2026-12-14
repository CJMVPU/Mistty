import Darwin
import Synchronization

/// Each shared grid has independent grayscale and color planes, glyph locations and Unicode face matches.
/// The grid's reader/writer lock protects borrows across terminal, shaping and Metal threads.
nonisolated final class FontRasterResources {
    private static let serial = Atomic<UInt64>(1)
    let id: UInt64
    let grayscale, color: TerminalGlyphAtlas
    let glyphs: TerminalGlyphCache
    let lock: ReadWriteLock
    let matches: UnsafeMutablePointer<FontMatchTable>

    init?(atlasSize: UInt32 = 512, allocate: (Int, Int) -> UnsafeMutableRawPointer? = { calloc($0, $1) }) {
        guard let grayscale = TerminalGlyphAtlas(size: atlasSize, depth: 1),
              let color = TerminalGlyphAtlas(size: atlasSize, depth: 4),
              let header = allocate(1, MemoryLayout<FontMatchTable>.stride) else { return nil }
        var table = FontMatchTable()
        let glyphs = TerminalGlyphCache()
        guard table.reserveMatch(allocate: allocate), glyphs.reserve(allocate: allocate),
              let lock = ReadWriteLock(allocate: allocate) else {
            free(table.slots)
            free(header)
            return nil
        }
        self.lock = lock
        self.grayscale = grayscale
        self.color = color
        self.glyphs = glyphs
        matches = header.bindMemory(to: FontMatchTable.self, capacity: 1)
        matches.initialize(to: table)
        id = Self.serial.wrappingAdd(1, ordering: .relaxed).oldValue
    }

    deinit {
        free(matches.pointee.slots)
        matches.deinitialize(count: 1)
        free(matches)
    }
}
