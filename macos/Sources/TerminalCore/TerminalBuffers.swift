nonisolated extension TerminalBufferHeap {
    func allocate(_ length: Int) -> UnsafeMutablePointer<UInt8>? {
        ScreenMemory(owner: owner).allocate(length, alignment: 1)?.assumingMemoryBound(to: UInt8.self)
    }

    func release(_ bytes: UnsafeMutablePointer<UInt8>, _ length: Int, owner allocatedBy: HistoryBlockAllocator? = nil) {
        ScreenMemory(owner: allocatedBy ?? owner).release(bytes, length, alignment: 1)
    }
}

// All pointers in the terminal value refer to independently owned allocations.
// Inline tabs are addressed only during a borrow, so moving the terminal is safe.
nonisolated extension TerminalTabStorage {
    static let interval = 8
    static let inlineCount = MemoryLayout.size(ofValue: Self().inline_stops)

    mutating func withBits(_ body: (UnsafeMutableBufferPointer<UInt8>) -> Void) {
        if let heap_bytes {
            body(.init(start: heap_bytes, count: heap_length))
        } else {
            withUnsafeMutableBytes(of: &inline_stops) { body($0.bindMemory(to: UInt8.self)) }
        }
    }

    mutating func reset() {
        let columns = cols
        withBits { TerminalTabStops(bytes: $0).reset(columns: columns, interval: Self.interval) }
    }

    mutating func reserve(_ columns: Int, heap: TerminalBufferHeap) -> Bool {
        let count = columns / 8 + (columns % 8 == 0 ? 0 : 1)
        if count > max(Self.inlineCount, heap_length) {
            guard let newBytes = heap.allocate(count) else { return false }
            withBits { old in
                newBytes.update(from: old.baseAddress!, count: old.count)
                (newBytes + old.count).initialize(repeating: 0, count: count - old.count)
            }
            if let heap_bytes { heap.release(heap_bytes, heap_length, owner: owner) }
            owner = heap.owner
            heap_bytes = newBytes
            heap_length = count
        }
        cols = columns
        return true
    }

    static func fresh(columns: Int, heap: TerminalBufferHeap) -> Self? {
        var tabs = Self()
        guard tabs.reserve(columns, heap: heap) else { return nil }
        tabs.reset()
        return tabs
    }

    mutating func close(_ heap: TerminalBufferHeap) {
        if let heap_bytes { heap.release(heap_bytes, heap_length, owner: owner) }
        self = .init()
    }
}

nonisolated extension TerminalStart {
    func open(buffers: UnsafeMutablePointer<TerminalBuffers>, geometry: UnsafeMutablePointer<TerminalGeometry>,
              modes: UnsafeMutablePointer<TerminalModeStorage>) -> ScreenResources? {
        let factory = primary
        guard let primary = factory.create() else { return nil }
        let lifetime = factory.lifetime!
        guard let fresh = TerminalTabStorage.fresh(columns: Int(cols), heap: heap) else {
            lifetime.dispose(primary.screen, owned: true)
            return nil
        }
        screens.initialize(to: .init(primary: primary.screen))
        buffers.initialize(to: .init(heap: heap, tabs: fresh, title: .init(), directory: .init()))
        geometry.pointee = .init(columns: cols, rows: rows)
        modes.pointee = .init(values: default_modes, saved: TerminalMode.initialBits, defaults: default_modes,
                              mouse_tracking: MouseTracking.disabled.rawValue, mouse_format: MouseWireFormat.x10.rawValue)
        preferences.pointee = .init(is_default: true, default_style: cursor_style, default_blink: cursor_blink)
        preferences.pointee.update(.select, value: 0, cursor: primary.fields.scroll.cursor, modes: modes)
        return primary.fields
    }
}

nonisolated extension TerminalBuffers {
    mutating func store(_ field: OSCMetadata.Field, _ bytes: UnsafePointer<UInt8>, _ count: Int) -> Bool {
        switch field {
        case .title: title.replace(bytes, length: count, heap: heap)
        case .directory: directory.replace(bytes, length: count, heap: heap)
        }
    }

    mutating func reset() {
        tabs.reset()
        directory.length = 0
        title.length = 0
    }

    mutating func close() {
        tabs.close(heap)
        directory.close(heap)
        title.close(heap)
    }
}

// Session holds the enclosing record stationary until every worker has joined.
// The screen factory borrows its options while creating the primary screen.
// ScreenMemory owns custom colors across reloads and releases them on close.
nonisolated enum TerminalGridFlags {
    static let modifyOtherKeys: UInt16 = 1 << 2
    static let shiftCapture: UInt16 = 3 << 3
    static let palette: UInt16 = 1 << 10
    static let reverseColors: UInt16 = 1 << 11
    static let clear: UInt16 = 1 << 12
    static let preedit: UInt16 = 1 << 13
    static let focused: UInt16 = 1 << 5
    static let visible: UInt16 = 1 << 6
    static let pullScrollback: UInt16 = 1 << 7
    static let initial = focused | visible | pullScrollback
}

nonisolated extension TerminalGrid {
    func open(size: (columns: UInt16, rows: UInt16), cell: SessionCellSize, defaults: SessionGridDefaults) -> Bool {
        guard size.columns > 0 && size.rows > 0 else { return false }
        initializeRegisters()
        var factory = resources.screen
        factory.options.cols = size.columns
        factory.options.rows = size.rows
        factory.options.max_bytes = defaults.has_scrollback_bytes ? defaults.scrollback_bytes : -1
        factory.options.max_lines = defaults.has_scrollback_lines ? defaults.scrollback_lines : -1
        factory.image_budget = defaults.image_budget
        var flags = TerminalMode.initialBits
        if defaults.grapheme_clusters { flags |= TerminalMode.graphemeCluster.mask }
        if defaults.cursor_blink != 0 { flags |= TerminalMode.cursorBlinking.mask }
        let start = TerminalStart(screens: screens, primary: factory, heap: heap, preferences: cursor, default_modes: flags,
                                  cols: size.columns, rows: size.rows, cursor_style: defaults.cursor_style,
                                  cursor_blink: defaults.cursor_blink < 0 ? 2 : UInt8(defaults.cursor_blink))
        guard let opened = start.open(buffers: buffers, geometry: geometry, modes: modes) else { return false }
        primaryStorage = opened
        if let values = defaults.palette {
            let palette = state.pointer(to: \.colors.palette)!
            guard palette.setDefaults(builtIn: resources.builtIn, memory: .init(owner: heap.owner), color: { values[$0].terminalWord }) else {
                close()
                return false
            }
        }
        state.pointee.colors.background.default_rgb = defaults.background.terminalWord
        state.pointee.colors.foreground.default_rgb = defaults.foreground.terminalWord
        state.pointee.colors.cursor.default_rgb = defaults.has_cursor ? defaults.cursor.terminalWord : .max
        geometry.pointee.width_px = UInt32(size.columns) * cell.width
        geometry.pointee.height_px = UInt32(size.rows) * cell.height
        return true
    }

    func close() {
        buffers.pointee.close()
        primaryStorage = nil
        alternateStorage = nil
        screens.pointee.close(lifetime)
        state.pointer(to: \.colors.palette)!.releaseOriginal(builtIn: resources.builtIn, memory: .init(owner: heap.owner))
        // Only the standalone OSC 72 parser can own a backend registration.
    }
}

nonisolated extension UnsafeMutablePointer where Pointee == GridPalette {
    private static var byteCount: Int { 256 * MemoryLayout<UInt32>.stride }

    func releaseOriginal(builtIn: UnsafePointer<UInt32>, memory: ScreenMemory) {
        if let original = pointee.original, original != builtIn {
            memory.release(UnsafeMutableRawPointer(mutating: original), Self.byteCount)
            pointee.original = builtIn
        }
    }

    // Compare just the RGB bits. The packed host format has a padding byte.
    // Allocate before changing the defaults and retain OSC overrides.
    func setDefaults(builtIn: UnsafePointer<UInt32>, memory: ScreenMemory, color: (Int) -> UInt32) -> Bool {
        let custom = (0..<256).contains { color($0) & 0xffffff != builtIn[$0] & 0xffffff }
        if custom {
            let storage: UnsafeMutablePointer<UInt32>
            if let existing = pointee.original, existing != builtIn {
                storage = .init(mutating: existing)
            } else {
                guard let buffer = memory.allocate(Self.byteCount) else { return false }
                storage = buffer.bindMemory(to: UInt32.self, capacity: 256)
            }
            for index in 0..<256 { storage[index] = color(index) & 0xffffff }
            pointee.original = UnsafePointer(storage)
        } else {
            releaseOriginal(builtIn: builtIn, memory: memory)
        }
        let mask = UnsafeRawPointer(pointer(to: \.mask)!).assumingMemoryBound(to: UInt64.self)
        let current = UnsafeMutableRawPointer(pointer(to: \.current)!).assumingMemoryBound(to: UInt32.self)
        for index in 0..<256 where mask[index >> 6] & (1 << (index & 63)) == 0 {
            current[index] = pointee.original[index]
        }
        return true
    }
}

/// Value snapshot independent of the configuration generation and its palette.
nonisolated struct GridReload: Sendable {
    let background, foreground, cursor: UInt32
    let palette: [UInt32]?
    let shape, blink: UInt8
    let imageBudget: UInt64

    init(_ defaults: SessionGridDefaults) {
        background = defaults.background.terminalWord
        foreground = defaults.foreground.terminalWord
        cursor = defaults.has_cursor ? defaults.cursor.terminalWord : .max
        palette = defaults.palette.map { UnsafeBufferPointer(start: $0, count: 256).map(\.terminalWord) }
        shape = defaults.cursor_style
        blink = defaults.cursor_blink < 0 ? 2 : UInt8(defaults.cursor_blink)
        imageBudget = UInt64(bitPattern: Int64(defaults.image_budget))
    }
}

nonisolated extension TerminalGrid {
    func reload(_ config: GridReload) -> Bool {
        let builtIn = resources.builtIn
        let memory = ScreenMemory(owner: heap.owner)
        let limit = config.imageBudget
        let screens = state.pointee.screens
        let primary = lifetime.storage(of: screens.primary)
        let alternate = screens.alternate.map { lifetime.storage(of: $0) }
        let active = screens.active_key == 0 ? primary : alternate!
        let preferences = state.pointer(to: \.cursor)!
        let modes = state.pointer(to: \.modes)!
        preferences.pointee.update(.configureShape, value: config.shape, cursor: active.scroll.cursor, modes: modes)
        preferences.pointee.update(.configureBlink, value: config.blink, cursor: active.scroll.cursor, modes: modes)

        let palette = state.pointer(to: \.colors.palette)!
        let changed = palette.setDefaults(builtIn: builtIn, memory: memory) { config.palette?[$0] ?? builtIn[$0] }
        if !changed { _ = palette.setDefaults(builtIn: builtIn, memory: memory) { builtIn[$0] } }
        state.pointee.flags |= TerminalGridFlags.palette
        state.pointee.colors.background.default_rgb = config.background
        state.pointee.colors.foreground.default_rgb = config.foreground
        state.pointee.colors.cursor.default_rgb = config.cursor
        primary.imageStore.setLimit(limit)
        alternate?.imageStore.setLimit(limit)
        return changed
    }
}
