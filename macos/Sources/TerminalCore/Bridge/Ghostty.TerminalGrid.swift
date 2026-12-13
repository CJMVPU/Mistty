import Darwin
import GhosttyKit

/// All grids borrow immutable reader metadata, the canonical palette and
/// the process temporary directory. No backend allocator or I/O vtable is used.
nonisolated final class TerminalGridResources: @unchecked Sendable {
    static let shared = TerminalGridResources()
    let screen: ScreenFactory
    let builtIn: UnsafePointer<UInt32>
    private let path: UnsafeMutablePointer<UInt8>

    private init() {
        var reader = ActiveCursorAccess()
        reader.reader.header = MemoryLayout<HistoryNodeRecord>.offset(of: \.header)!
        reader.reader.residency = MemoryLayout<HistoryNodeRecord>.offset(of: \.cold)!
        reader.reader.dimensions = MemoryLayout<HistoryNodeRecord>.offset(of: \.header.size)!
        reader.reader.advise = true
        let access = UnsafeMutablePointer<ActiveCursorAccess>.allocate(capacity: 1)
        access.initialize(to: reader)

        let directory = getenv("TMPDIR") ?? getenv("TMP")
        var bytes = directory.map { Array(UnsafeRawBufferPointer(start: $0, count: strlen($0))) } ?? Array("/tmp".utf8)
        while bytes.last == 47 { bytes.removeLast() }
        path = .allocate(capacity: max(1, bytes.count))
        path.initialize(from: bytes, count: bytes.count)
        var factory = ScreenFactory()
        factory.lifetime = UnsafePointer(access)
        factory.image_policy = .init(temporary_directory: UnsafePointer(path), temporary_length: bytes.count, file: true, shared_memory: true)
        screen = factory

        let colors = UnsafeMutablePointer<UInt32>.allocate(capacity: 256)
        colors.initialize(from: Self.palette, count: 256)
        builtIn = UnsafePointer(colors)
    }

    deinit {
        builtIn.deallocate()
        screen.lifetime.deallocate()
        path.deallocate()
    }

    /// Stored in the terminal's little-endian RGB representation.
    private static var palette: [UInt32] {
        let ansi: [UInt32] = [
            0x1d1f21, 0xcc6666, 0xb5bd68, 0xf0c674, 0x81a2be, 0xb294bb, 0x8abeb7, 0xc5c8c6,
            0x666666, 0xd54e53, 0xb9ca4a, 0xe7c547, 0x7aa6da, 0xc397d8, 0x70c0b1, 0xeaeaea
        ]
        var result = ansi.map { $0.byteSwapped >> 8 }
        let levels: [UInt32] = [0, 95, 135, 175, 215, 255]
        for red in levels {
            for green in levels {
                for blue in levels { result.append(red | green << 8 | blue << 16) }
            }
        }
        for i in 0..<24 { result.append(UInt32(8 + i * 10) * 0x010101) }
        return result
    }
}

/// The session retains the allocation through the last worker join. A grid is
/// initialized before any backend sees it, and owns its palette and registers.
nonisolated final class TerminalGrid {
    let state: UnsafeMutablePointer<ghostty_terminal_grid_s>
    let resources = TerminalGridResources.shared
    var primaryStorage: ScreenResources!
    var alternateStorage: ScreenResources?
    var alternateGeneration: Int = 0

    init?() {
        guard let memory = malloc(MemoryLayout<ghostty_terminal_grid_s>.stride) else { return nil }
        state = memory.bindMemory(to: ghostty_terminal_grid_s.self, capacity: 1)
        state.initialize(to: .init())
    }

    deinit {
        state.deinitialize(count: 1)
        free(state)
    }

    var heap: TerminalBufferHeap { .init(owner: resources.screen.allocator) }
    var lifetime: UnsafePointer<ActiveCursorAccess> { resources.screen.lifetime }
    var buffers: UnsafeMutablePointer<TerminalBuffers> { state.pointer(to: \.buffers)! }
    var geometry: UnsafeMutablePointer<TerminalGeometry> { state.pointer(to: \.geometry)! }
    var screens: UnsafeMutablePointer<TerminalScreens> { state.pointer(to: \.screens)! }
    var modes: UnsafeMutablePointer<TerminalModeStorage> { state.pointer(to: \.modes)! }
    var cursor: UnsafeMutablePointer<ghostty_cursor_preferences_s> { state.pointer(to: \.cursor)! }
    var colors: UnsafeMutablePointer<UInt32> {
        UnsafeMutableRawPointer(state.pointer(to: \.colors.palette.current)!).assumingMemoryBound(to: UInt32.self)
    }

    func initializeRegisters() {
        state.pointee = .init()
        state.pointee.previous_scalar = .max
        state.pointee.mouse_shape = Int32(GHOSTTY_MOUSE_SHAPE_TEXT.rawValue)
        state.pointee.flags = TerminalGridFlags.initial
        let unset = ghostty_dynamic_color_s(override_rgb: .max, default_rgb: .max)
        state.pointee.colors.background = unset
        state.pointee.colors.foreground = unset
        state.pointee.colors.cursor = unset
        state.pointee.colors.palette.original = resources.builtIn
        colors.update(from: resources.builtIn, count: 256)
    }
}

typealias GridPalette = ghostty_grid_palette_s
