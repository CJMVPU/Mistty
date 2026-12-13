import Darwin
import Synchronization

/// Each shared grid has independent grayscale and color planes, glyph locations and Unicode face matches.
/// The grid's reader/writer lock protects borrows across terminal, shaping and Metal threads.
nonisolated final class FontRasterResources {
    private static let serial = Atomic<UInt64>(1)
    let id: UInt64
    let grayscale, color: TerminalGlyphAtlas
    let glyphs: TerminalGlyphCache
    let lock: UnsafeMutablePointer<pthread_rwlock_t>
    let matches: UnsafeMutablePointer<FontMatchTable>

    init?(atlasSize: UInt32 = 512, allocate: (Int, Int) -> UnsafeMutableRawPointer? = { calloc($0, $1) }) {
        guard let grayscale = TerminalGlyphAtlas(size: atlasSize, depth: 1),
              let color = TerminalGlyphAtlas(size: atlasSize, depth: 4),
              let header = allocate(1, MemoryLayout<FontMatchTable>.stride) else { return nil }
        var table = FontMatchTable()
        let glyphs = TerminalGlyphCache()
        guard table.reserveMatch(allocate: allocate), glyphs.reserve(allocate: allocate) else {
            free(table.slots)
            free(header)
            return nil
        }
        guard let lockMemory = allocate(1, MemoryLayout<pthread_rwlock_t>.stride) else {
            free(table.slots)
            free(header)
            return nil
        }
        let lock = lockMemory.bindMemory(to: pthread_rwlock_t.self, capacity: 1)
        lock.initialize(to: pthread_rwlock_t())
        guard pthread_rwlock_init(lock, nil) == 0 else {
            lock.deinitialize(count: 1)
            free(lock)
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
        let status = pthread_rwlock_destroy(lock)
        precondition(status == 0)
        lock.deinitialize(count: 1)
        free(lock)
        free(matches.pointee.slots)
        matches.deinitialize(count: 1)
        free(matches)
    }
}
