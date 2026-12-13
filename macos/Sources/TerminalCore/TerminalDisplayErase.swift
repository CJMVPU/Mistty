nonisolated extension TerminalGrid {
    func eraseDisplay(_ command: VTCSICommand, edit: TerminalEditView, fields: ActiveScrollFields) -> Bool {
        let mode: TerminalDisplayErase = switch command.operation {
        case .eraseDisplayBelow: .below
        case .eraseDisplayAbove: .above
        case .eraseDisplayComplete: .complete
        case .eraseDisplayScrollback: .scrollback
        case .eraseDisplayScrollComplete: .scrollComplete
        default: preconditionFailure("Expected ED or DECSED")
        }
        return erase(mode, edit: edit, fields: fields, selective: command.first != 0)
    }

    private func erase(_ mode: TerminalDisplayErase, edit: TerminalEditView, fields: ActiveScrollFields, selective: Bool) -> Bool {
        if mode == .complete {
            state.pointee.scroll_state.viewport_serial &+= 1
            state.pointee.scroll_state.viewport_animate = false
            state.pointee.scroll_state.viewport_fraction = 0
            fields.images_dirty.pointee = true
            fields.history.grid.navigate(.active, amount: 0, target: nil, reader: fields.access.pointer(to: \.reader)!)
        }
        return mode.run(grid: state, storage: activeStorage, edit: edit, fields: fields, selective: selective)
    }
}

nonisolated extension TerminalDisplayErase {
    /// Returns true only when a failed ED22 needed the ED2 fallback.
    func run(grid: UnsafeMutablePointer<NativeTerminalGrid>, storage: ScreenResources,
             edit: TerminalEditView, fields: ActiveScrollFields, selective: Bool) -> Bool {
        let screen = LiveEraseScreen(grid: grid, storage: storage, edit: edit, fields: fields, selective: selective)
        let registry = grid.pointee.screens
        let clear = apply(to: screen, cursorRow: edit.cursor.pointee.y, rows: edit.geometry.pointee.rows,
                          primary: registry.active == registry.primary)
        if clear { grid.pointee.flags |= TerminalGridFlags.clear }
        return clear && self == .scrollComplete
    }
}

private nonisolated struct LiveEraseScreen: DisplayEraseScreen {
    let grid: UnsafeMutablePointer<NativeTerminalGrid>
    let storage: ScreenResources
    let edit: TerminalEditView
    let fields: ActiveScrollFields
    let selective: Bool
    var active: ActiveScreenCursor { .init(cursor: edit.cursor, access: edit.access) }

    func begin(full: Bool) {
        edit.terminal_revision.pointee &+= 1
        if full {
            grid.pointee.scroll_state.epoch &+= 1
            grid.pointee.scroll_state.viewport_fraction = 0
        }
    }

    func lastRowIsPrompt() -> Bool {
        let last = active.activeRow(edit.geometry.pointee.rows - 1)
        return (active.page(last).pointee.rowHeaders[Int(last.y)] >> 37) & 3 != 0
    }

    func scroll() -> Bool {
        var history = storage.grid
        return history.scrollClear(active: active, revision: edit.screen_revision, imagesDirty: fields.images_dirty)
    }

    func eraseLine(left: Bool) {
        edit.apply(.init(kind: .line, operation: left ? 1 : 0, second: selective ? 1 : 0))
    }

    func eraseRows(_ range: Range<UInt16>) {
        let protect = TerminalCharacterProtection(rawValue: edit.protection.pointee)!.respects(selective)
        active.clearRows(from: active.activeRow(range.lowerBound), through: active.activeRow(range.upperBound - 1),
                         blank: active.blankCell, selective: protect, revision: edit.screen_revision)
    }

    func finish() {
        active.cursor.pointee.pending_wrap = 0
        deleteImages(visibleOnly: false)
    }

    func deleteImages(visibleOnly: Bool) {
        let placements = storage.images
        guard placements.images.pointee.count != 0 || placements.table.pointee.count != 0 else { return }
        let store = storage.imageStore
        withUnsafePointer(to: store) { images in
            let geometry = edit.geometry.pointee
            let pages = fields.history.grid.pointee
            let access = KittyDeleteAccess(images: images, tail: pages.pages.last,
                cell: .init(width: geometry.width_px / UInt32(geometry.cols), height: geometry.height_px / UInt32(geometry.rows)),
                dimensions: active.dimensions, rows: pages.rows, columns: pages.cols, terminal_columns: geometry.cols,
                cursor_x: edit.cursor.pointee.x, cursor_y: edit.cursor.pointee.y)
            var command = KittyDeleteCommand()
            if visibleOnly { command.kind = UInt8(ascii: "a") }
            command.delete_images = true
            var deletion = KittyDeletion(command: command, access: access)
            deletion.execute()
            if deletion.changed { KittyPlacements(access: placements).changed() }
        }
    }

    func eraseHistory() {
        edit.screen_revision.pointee &+= 1
        // Remove anchored placements before moving their tracked pins.
        let pages = fields.history.grid!
        let rows = Int(pages.pointee.total_rows) - Int(pages.pointee.rows)
        if rows > 0 {
            let images = storage.images
            if images.table.pointee.count > 0 {
                let top = PagePosition(node: pages.pointee.pages.first!, y: 0, x: 0, garbage: false)
                KittyPlacements(access: images).eraseHistory(origin: top, through: nil, dimensions: active.dimensions, historyRows: rows)
            }
        }
        fields.history.clearHistory()
        active.reload(tail: pages.pointer(to: \.pages.last)!, visibleRows: pages.pointee.rows)
        fields.images_dirty.pointee = true
    }
}

nonisolated extension TerminalGrid {
    /// Resolve pointers only while holding the current screen lock. This is
    /// shared by the PTY scalar writer and explicit clear commands.
    func editView(_ screen: ScreenResources) -> TerminalEditView {
        let tabs = buffers.pointer(to: \.tabs)!
        let stops = tabs.pointee.heap_bytes ?? UnsafeMutableRawPointer(tabs.pointer(to: \.inline_stops)!).assumingMemoryBound(to: UInt8.self)
        return .init(cursor: screen.scroll.cursor, access: screen.scroll.access, geometry: geometry,
                     terminal_revision: state.pointer(to: \.accessibility_revision), screen_revision: screen.scroll.revision,
                     protection: screen.protection, stops: stops,
                     stop_bytes: tabs.pointee.heap_bytes == nil ? TerminalTabStorage.inlineCount : tabs.pointee.heap_length,
                     modes: modes.pointee.values, interval: UInt8(TerminalTabStorage.interval))
    }

    var cursorAtPrompt: Bool {
        guard screens.pointee.active_key == 0 else { return false }
        let cursor = activeStorage.scroll.cursor.pointee
        return cursor.semantic_content != 0 || ((cursor.page_row.pointee >> 37) & 3) != 0
    }

    /// Return true only when the shell should repaint its prompt. The app
    /// checks the current screen before accepting a key binding, but a queued
    /// command can arrive after a switch to the alternate screen.
    func clearScreen(history: Bool) -> Bool {
        guard screens.pointee.active_key == 0 else { return false }
        let screen = activeStorage
        let fields = screen.scroll
        if screen.selection.pointee.start != nil {
            screen.selection.pointee.replace(with: .init(), in: &fields.history.grid.pointee.tracked_pins)
            screen.dirty.pointee |= 1
        }
        let edit = editView(screen)
        if history { _ = erase(.scrollback, edit: edit, fields: fields, selective: false) }
        if cursorAtPrompt {
            _ = erase(.complete, edit: edit, fields: fields, selective: false)
            return true
        }

        let live = LiveEraseScreen(grid: state, storage: screen, edit: edit, fields: fields, selective: false)
        let rows = edit.cursor.pointee.y
        if rows > 0 {
            let history = fields.history
            fields.revision.pointee &+= 1
            history.growth.count.mark()
            let first = live.active.activeRow(0)
            let last = live.active.activeRow(rows - 1)
            let removed = history.remove(from: first, through: last, history: false)
            if removed >= 0 { history.growth.fixViewport(afterRemoving: removed) }
            live.active.reload(tail: history.grid.pointer(to: \.pages.last)!, visibleRows: history.grid.pointee.rows)
        }
        live.deleteImages(visibleOnly: true)
        return false
    }
}
