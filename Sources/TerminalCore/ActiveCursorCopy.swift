// Coordinates and pen attributes can cross screens. The registered pin, cached
// row/cell addresses, style ID and owned link always belong to the destination.
nonisolated extension ActiveScreenCursor {
    func copy(from source: ActiveCursorStorage, hyperlink: Bool) -> (style: CapacityStatus, link: CapacityStatus) {
        let requested = hyperlink && source.hyperlink_id != 0 ? source.hyperlink : nil
        let sharesLink = requested != nil && requested == cursor.pointee.hyperlink
        if !sharesLink { endLink() }

        let oldStyle = cursor.pointee.style
        cursor.pointee.style = source.style
        let status = setStyle(nil)
        guard status == .success else {
            // An unsuccessful interning attempt can already have released the old
            // style reference. Reacquire it on the current page before returning.
            cursor.pointee.style = oldStyle
            bindStyle(.restoring)
            if sharesLink { endLink() }
            refresh()
            return (status, .success)
        }
        cursor.pointee.cursor_style = source.cursor_style
        cursor.pointee.pending_wrap = source.pending_wrap
        cursor.pointee.protected_cell = source.protected_cell
        cursor.pointee.semantic_content = source.semantic_content
        cursor.pointee.semantic_content_clear_eol = source.semantic_content_clear_eol
        cursor.pointee.hyperlink_implicit_id = source.hyperlink_implicit_id
        position(x: source.x, y: source.y)

        // A self-copy may have replaced its page while binding the style. Use
        // the currently owned handle in that case; the old address can be stale.
        if let link = sharesLink ? cursor.pointee.hyperlink : requested {
            let result = copyLink(from: link)
            if result != .success, sharesLink { endLink() }
            return (.success, result)
        }
        return (.success, .success)
    }
}

// xterm saves before attempting to allocate the alternate screen. Commands
// completed before a failed selection remain observable on the old screen.
nonisolated extension ScreenSwitchState {
    func apply(_ mode: TerminalMode, enabled: Bool) -> Int8 {
        apply(mode, enabled: enabled) { clear_screen(context) }
    }

    func apply(_ mode: TerminalMode, enabled: Bool, clear: () -> Void) -> Int8 {
        revision.pointee &+= 1
        let alternate = screens.pointee.active_key != 0
        let savedMode = mode == .altScreenSaveCursorClearEnter
        if savedMode && enabled {
            current.save(modes.pointee)
        } else if mode == .altScreen && !enabled && alternate {
            clear()
        }
        guard let selected = select(alternate: enabled) else { return -1 }
        let active = ActiveScreenCursor(cursor: selected.cursor, access: access)
        if savedMode {
            if !enabled {
                let saved = selected.savedValue
                saved.restore(active, charset: selected.charset, modes: modes, geometry: geometry.pointee)
                return 0
            }
            clear()
        }
        guard enabled != alternate else { return 0 }
        selected.revision.pointee &+= 1
        return Int8(active.copy(from: current.cursor.pointee, hyperlink: false).style.rawValue)
    }
}
