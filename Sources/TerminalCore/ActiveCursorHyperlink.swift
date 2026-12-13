// The heap handle keeps URI and identifier bytes valid across changes of page.
// Each page-local ID owns a separate reference in that page's link table.
nonisolated extension ActiveScreenCursor {
    func endLink() {
        if cursor.pointee.hyperlink != nil { releaseReferences(pin, style: 0, link: cursor.pointee.hyperlink_id) }
        discardLink()
    }

    // Reset already discarded the page that held the reference.
    func discardLink() {
        if let owner = cursor.pointee.hyperlink { OwnedCursorLink.destroy(owner) }
        cursor.pointee.hyperlink = nil
        cursor.pointee.hyperlink_id = 0
    }

    func copyLink(from owner: UnsafeMutablePointer<OwnedCursorLink>) -> CapacityStatus { beginLink(OwnedCursorLink.view(owner)) }

    func beginLink(_ source: PageHyperlinkInput) -> CapacityStatus {
        var key = source
        let implicit = key.explicit_id == nil
        if implicit { key.implicit_id = cursor.pointee.hyperlink_implicit_id }
        // Copy before ending the old link. Either input slice can borrow from
        // that link, and several independent capacity increases may be needed.
        guard let owned = OwnedCursorLink.copy(key, memory: .init()) else { return .outOfMemory }
        endLink()
        if implicit { cursor.pointee.hyperlink_implicit_id &+= 1 }
        let status = installLink(owned, grow: true)
        if implicit && status != .success { cursor.pointee.hyperlink_implicit_id &-= 1 }
        return status
    }

    // Takes ownership of the detached heap handle, including on failure.
    private func installLink(_ owner: UnsafeMutablePointer<OwnedCursorLink>, grow: Bool) -> CapacityStatus {
        let key = OwnedCursorLink.view(owner)
        while true {
            let view = HistoryPageView(borrowing: page(pin))
            let interner = PageHyperlinkInterner(base: view.memory, store: view.links)
            if !grow, let existing = interner.retainExisting(key) {
                cursor.pointee.hyperlink = owner
                cursor.pointee.hyperlink_id = existing
                return .success
            }
            let id = interner.acquire(uri: key.uri, length: key.uri_length, explicit: key.explicit_id.map(UnsafeRawPointer.init),
                                      payload: key.explicit_id == nil ? UInt64(key.implicit_id) : UInt64(key.id_length), preferred: 0)
            if id > 0 {
                cursor.pointee.hyperlink = owner
                cursor.pointee.hyperlink_id = UInt16(id)
                return .success
            }
            let adjustment: Adjustment
            switch id {
            case -1: adjustment = .strings
            case -2: adjustment = .links
            case -3: adjustment = .rehash
            default: preconditionFailure("invalid page hyperlink interner result")
            }
            let status = grow ? adjustPage(adjustment, at: pin) : .outOfSpace
            if status != .success {
                OwnedCursorLink.destroy(owner)
                return status
            }
        }
    }

    func bindDetachedLink(_ owner: UnsafeMutablePointer<OwnedCursorLink>, replaced: Bool) {
        if replaced {
            // The page replacement is still being published. Keep the existing
            // implicit ID and avoid recursively replacing the new page.
            _ = installLink(owner, grow: false)
        } else {
            _ = copyLink(from: owner)
            OwnedCursorLink.destroy(owner)
        }
    }

    func attachLink() -> CapacityStatus {
        while let owner = cursor.pointee.hyperlink {
            let page = ScalarPage(self.page(pin))
            let id = cursor.pointee.hyperlink_id
            let links = PageHyperlinks(base: page.base, store: page.links)
            let key = UInt32(UnsafeMutableRawPointer(cursor.pointee.page_cell) - page.base)
            if links.set(key, row: cursor.pointee.page_row, id: id) {
                links.retain(id)
                return .success
            }
            // A full cell map needs a new page. Keep its cursor reference in
            // the old mapping until growth commits and keep the heap strings
            // separate so reloading the cursor cannot drop or replace them.
            cursor.pointee.hyperlink = nil
            cursor.pointee.hyperlink_id = 0
            let grown = adjustPage(.links, at: pin)
            if grown != .success {
                cursor.pointee.hyperlink = owner
                cursor.pointee.hyperlink_id = id
                return grown
            }
            let rebound = installLink(owner, grow: true)
            if rebound != .success { return rebound }
        }
        return .success
    }
}
