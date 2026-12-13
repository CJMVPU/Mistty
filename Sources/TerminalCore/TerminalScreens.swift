// The record contains no self pointers. Standalone callers may move it after
// creation. A live grid caches field views only for stationary screens.
nonisolated extension ScreenFactory {
    func create(in provided: UnsafeMutableRawPointer? = nil) -> (screen: UnsafeMutableRawPointer, fields: ScreenResources)? {
        let heap = ScreenMemory(owner: allocator)
        let bytes = MemoryLayout<ScreenRecord>.stride
        guard let screen = provided ?? heap.allocate(bytes) else { return nil }
        let record = screen.bindMemory(to: ScreenRecord.self, capacity: 1)
        record.initialize(to: .init())
        record.pointee.io = io
        record.pointee.alloc = allocator
        record.pointee.pages.pool.alloc = allocator
        record.pointee.pages.pool.vm_tag = ScreenPageHeader.poolTag
        record.pointee.no_scrollback = options.max_bytes == 0
        record.pointee.cursor.cursor_style = CursorShape.block.rawValue
        record.pointee.charset = ScreenCharset.initial
        record.pointee.kitty_images.next_image_id = 2_147_483_647
        record.pointee.kitty_images.image_limits = image_policy
        record.pointee.kitty_images.budget.limit = UInt64(bitPattern: Int64(image_budget))
        let fields = lifetime.storage(of: screen)
        var slot: PinSlot?
        guard fields.grid.create(options, cursor: &slot) else {
            record.deinitialize(count: 1)
            if provided == nil { heap.release(screen, bytes) }
            return nil
        }
        let active = fields.activeCursor
        active.cursor.pointee.page_pin = UnsafeMutableRawPointer(slot!).assumingMemoryBound(to: PagePosition.self)
        active.refresh()
        if fields.budget.pointee.limit == 0 {
            fields.images.dirty.pointee = true
            fields.images.generation.pointee = ImageResidency.nextGeneration()
        }
        return (screen, fields)
    }
}

// Field views never travel through a host callback. Rebuild the views after
// moving a standalone record or replacing the active alternate screen.
nonisolated struct ScreenResources {
    let record: UnsafeMutablePointer<ScreenRecord>
    let scroll: ActiveScrollFields
    var screen_allocator: UnsafeRawPointer

    var page_allocator: UnsafeRawPointer { .init(record.pointer(to: \.pages.pool.alloc)!) }
    var budget: UnsafeMutablePointer<ImageBudget> { record.pointer(to: \.kitty_images.budget)! }
    var loading: UnsafeMutablePointer<UnsafeMutablePointer<KittyPending>?> { record.pointer(to: \.kitty_images.loading)! }
    var image_policy: UnsafePointer<KittyInputPolicy> { .init(record.pointer(to: \.kitty_images.image_limits)!) }
    var next_image_id: UnsafeMutablePointer<UInt32> { record.pointer(to: \.kitty_images.next_image_id)! }
    var completion_peak: UnsafeMutablePointer<Int> { record.pointer(to: \.kitty_images.completion_peak_bytes)! }
    var selection: UnsafeMutablePointer<TrackedSelection> { record.pointer(to: \.tracked_selection)! }
    var saved: UnsafeMutablePointer<SavedCursorRegister> { record.pointer(to: \.saved_cursor)! }
    var has_saved: UnsafeMutablePointer<Bool> { record.pointer(to: \.has_saved_cursor)! }
    var charset: UnsafeMutablePointer<UInt16> { record.pointer(to: \.charset)! }
    var keyboard: UnsafeMutablePointer<KeyboardFlagStack> { record.pointer(to: \.kitty_keyboard)! }
    var protection: UnsafeMutablePointer<UInt8> { record.pointer(to: \.protected_mode)! }
    var dirty: UnsafeMutablePointer<UInt8> { record.pointer(to: \.dirty)! }
    var click: UnsafeMutablePointer<UInt8> { record.pointer(to: \.semantic_prompt.click)! }

    var prompt: PromptCursor {
        .init(row: record.pointer(to: \.cursor.page_row), column: record.pointer(to: \.cursor.x),
              semantic: record.pointer(to: \.cursor.semantic_content),
              clear_at_eol: UnsafeMutableRawPointer(record.pointer(to: \.cursor.semantic_content_clear_eol)!).assumingMemoryBound(to: Bool.self),
              seen: record.pointer(to: \.semantic_prompt.seen))
    }

    var images: KittyPlacementAccess {
        .init(table: record.pointer(to: \.kitty_images.placements), images: record.pointer(to: \.kitty_images.images),
              pins: record.pointer(to: \.pages.grid.tracked_pins), viewport_slot: UnsafePointer(record.pointer(to: \.pages.grid.viewport_pin)!),
              next_internal: record.pointer(to: \.kitty_images.next_internal_placement_id),
              generation: record.pointer(to: \.kitty_images.generation), dirty: scroll.images_dirty)
    }
}

nonisolated extension ScreenRecord {
    // The live cursor is embedded in its screen. Derive the enclosing record
    // each time, since a standalone screen may have moved after creation.
    static func containing(_ cursor: UnsafeRawPointer) -> UnsafeMutablePointer<Self> {
        let record = cursor - MemoryLayout<Self>.offset(of: \.cursor)!
        return UnsafeMutableRawPointer(mutating: record).assumingMemoryBound(to: Self.self)
    }
}

nonisolated extension UnsafePointer where Pointee == ActiveCursorAccess {
    func storage(of screen: UnsafeMutableRawPointer) -> ScreenResources {
        let record = screen.assumingMemoryBound(to: ScreenRecord.self)
        let edit = ScreenPageHeader.history(for: record)
        let scroll = ActiveScrollFields(history: edit, cursor: record.pointer(to: \.cursor), access: self,
                                        revision: record.pointer(to: \.accessibility_revision),
                                        images_dirty: record.pointer(to: \.kitty_images.dirty), no_history: record.pointee.no_scrollback)
        return ScreenResources(record: record, scroll: scroll, screen_allocator: .init(record.pointer(to: \.alloc)!))
    }

    @discardableResult
    func reset(_ screen: UnsafeMutableRawPointer) -> ActiveScreenCursor {
        let resources = storage(of: screen)
        resources.scroll.revision.pointee &+= 1
        resources.grid.reset()
        let active = resources.activeCursor
        active.discardLink()
        let slot = active.cursor.pointee.page_pin!
        slot.pointee.garbage = false
        active.cursor.pointee = .init()
        active.cursor.pointee.cursor_style = CursorShape.block.rawValue
        active.cursor.pointee.page_pin = slot
        active.refresh()
        resources.imageStore.clearImages()
        let selected = resources.selection.pointee.start != nil
        if selected { resources.selection.pointee.replace(with: .init(), in: &resources.grid.grid.pointee.tracked_pins) }
        resources.has_saved.pointee = false
        resources.charset.pointee = ScreenCharset.initial
        resources.keyboard.pointee = .init()
        resources.protection.pointee = 0
        resources.prompt.seen.pointee = false
        resources.click.pointee = 0
        if selected { resources.dirty.pointee |= 1 }
        return active
    }

    func dispose(_ screen: UnsafeMutableRawPointer, owned: Bool) {
        let resources = storage(of: screen)
        resources.imageStore.clearImages()
        resources.activeCursor.discardLink()
        resources.grid.destroy()
        let heap = ScreenMemory(resources.screen_allocator)
        resources.record.deinitialize(count: 1)
        if owned { heap.release(screen, MemoryLayout<ScreenRecord>.stride) }
    }
}

nonisolated extension TerminalScreens {
    init(primary screen: UnsafeMutableRawPointer) {
        self.init(primary: screen, alternate: nil, active: screen, alternate_generation: 0, active_key: 0)
    }

    mutating func select(alternate selectAlternate: Bool) {
        active = selectAlternate ? alternate! : primary
        active_key = selectAlternate ? 1 : 0
    }

    mutating func acquireAlternate(_ factory: ScreenFactory) -> ScreenResources? {
        if let alternate { return factory.lifetime.storage(of: alternate) }
        guard let created = factory.create() else { return nil }
        alternate = created.screen
        return created.fields
    }

    mutating func close(_ lifetime: UnsafePointer<ActiveCursorAccess>) {
        removeAlternate(lifetime)
        lifetime.dispose(primary, owned: true)
    }

    mutating func removeAlternate(_ lifetime: UnsafePointer<ActiveCursorAccess>) {
        guard let screen = alternate else { return }
        if active == screen { select(alternate: false) }
        alternate = nil
        alternate_generation &+= 1
        lifetime.dispose(screen, owned: true)
    }
}

// A failed allocation leaves the old screen active after its hyperlink has ended.
// Only a completed switch publishes a new selection and invalidates the viewport.
nonisolated extension ScreenSwitchState {
    func select(alternate: Bool) -> ScreenSwitchCursor? {
        revision.pointee &+= 1
        if alternate == (screens.pointee.active_key != 0) { return current }
        ActiveScreenCursor(cursor: current.cursor, access: access).endLink()
        let target: ScreenResources
        if alternate {
            guard let fields = screens.pointee.acquireAlternate(factory) else { return nil }
            target = fields
        } else {
            target = factory.lifetime.storage(of: screens.pointee.primary)
        }
        target.charset.pointee = current.charset.pointee
        if target.selection.pointee.start != nil {
            target.selection.pointee.replace(with: .init(), in: target.images.pins)
            target.dirty.pointee |= 1
        }
        target.images.dirty.pointee = true
        dirty_byte.pointee |= clear_mask
        scroll_epoch.pointee &+= 1
        viewport_fraction.pointee = 0
        screens.pointee.select(alternate: alternate)
        return target.binding
    }
}

nonisolated extension ScreenSwitchCursor {
    func save(_ modes: TerminalModeStorage) {
        saved.pointee = .init(cursor: cursor.pointee, charset: charset.pointee, modes: modes)
        has_saved.pointee = true
    }

    var savedValue: SavedCursorRegister { has_saved.pointee ? saved.pointee : .initial }
}

nonisolated extension ScreenResources {
    var activeCursor: ActiveScreenCursor { .init(cursor: scroll.cursor, access: scroll.access) }

    var grid: ScreenGridLifetime {
        let history = scroll.history
        return .init(storage: history.storage, grid: history.grid, allocator: page_allocator)
    }

    var binding: ScreenSwitchCursor {
        .init(cursor: scroll.cursor, saved: saved, has_saved: has_saved, charset: charset, revision: scroll.revision)
    }

    func scrollImages(_ geometry: TerminalGeometry) -> TerminalScrollImages? {
        guard images.table.pointee.count != 0 else { return nil }
        let tail = scroll.history.grid.pointer(to: \.pages.last)!
        return .init(placements: images, tail: UnsafePointer(tail), dimensions: scroll.access.pointee.dimensions,
                     cell: .init(width: geometry.width_px / UInt32(geometry.cols), height: geometry.height_px / UInt32(geometry.rows)))
    }
}

nonisolated extension TerminalGrid {
    /// Page, scroll and selection pointers expire when the grid lock is released.
    func textView() -> SurfaceTextView {
        let screen = activeStorage
        let fields = screen.scroll
        var view = SurfaceTextView()
        view.grid = fields.history.grid
        view.images_dirty = fields.images_dirty
        view.scroll_serial = state.pointer(to: \.scroll_state.viewport_serial)
        view.scroll_fraction = state.pointer(to: \.scroll_state.viewport_fraction)
        view.scroll_precision = state.pointer(to: \.scroll_state.viewport_precision)
        view.scroll_animate = state.pointer(to: \.scroll_state.viewport_animate)
        view.pages.reader = fields.access.pointer(to: \.reader)
        view.pages.allocator = screen.record.pointee.pages.pool.alloc
        view.selection = screen.selection.pointee
        view.terminal_epoch = state.pointee.accessibility_revision
        view.screen_epoch = fields.revision.pointee
        view.alternate = screens.pointee.active_key != 0
        view.screen_generation = view.alternate ? UInt64(screens.pointee.alternate_generation) : 0
        view.scale_x = 1
        view.scale_y = 1
        return view
    }

    // Called under the session lock. New writes restart the idle interval.
    func scanPrimaryHistory(expected: UInt64?) -> (activity: UInt64, pending: Bool) {
        let screen = primaryStorage!
        let history = screen.scroll.history
        let grid = history.grid!
        let activity = grid.pointee.page_compression.activity_serial
        guard expected == activity else { return (activity, false) }
        let storage = history.storage
        var context = HistoryCompression(pools: storage.pools,
            allocator: screen.page_allocator.assumingMemoryBound(to: HistoryBlockAllocator.self).pointee,
            layout: storage.layout, simulate_reclaim: !storage.advise, allow_discard: nil)
        return (activity, scanColdHistory(grid, using: &context, dimensions: screen.scroll.access.pointee.dimensions, mode: 0))
    }

    // Only registered screens are stationary. A resize can replace the alternate
    // at the same address, so compare the generation before using any field.
    var alternateFields: ScreenResources? {
        let registry = screens.pointee
        guard let alternate = registry.alternate else {
            alternateStorage = nil
            return nil
        }
        if alternateGeneration != registry.alternate_generation || alternateStorage == nil {
            alternateStorage = lifetime.storage(of: alternate)
            alternateGeneration = registry.alternate_generation
        }
        return alternateStorage
    }

    var activeStorage: ScreenResources {
        screens.pointee.active_key == 0 ? primaryStorage : alternateFields!
    }

    func withAlternateFactory<Result>(columns: UInt16, rows: UInt16, _ body: (ScreenFactory) -> Result) -> Result {
        var factory = resources.screen
        factory.options.cols = columns
        factory.options.rows = rows
        factory.options.max_bytes = 0
        factory.options.max_lines = -1
        factory.image_budget = Int(bitPattern: UInt(primaryStorage.budget.pointee.limit))
        factory.image_policy = primaryStorage.image_policy.pointee
        return body(factory)
    }

    func switchScreen(_ mode: TerminalMode, enabled: Bool, clear: () -> Void) -> Int8 {
        withAlternateFactory(columns: geometry.pointee.cols, rows: geometry.pointee.rows) { factory in
            let flags = UnsafeMutableRawPointer(state.pointer(to: \.flags)!).assumingMemoryBound(to: UInt8.self)
            let fields = activeStorage
            let change = ScreenSwitchState(context: nil, current: fields.binding, access: fields.scroll.access,
                modes: modes, geometry: geometry, revision: state.pointer(to: \.accessibility_revision), screens: screens,
                factory: factory, scroll_epoch: state.pointer(to: \.scroll_state.epoch),
                viewport_fraction: state.pointer(to: \.scroll_state.viewport_fraction), dirty_byte: flags + 1,
                clear_screen: nil, clear_mask: UInt8(TerminalGridFlags.clear >> 8))
            return change.apply(mode, enabled: enabled, clear: clear)
        }
    }
}
