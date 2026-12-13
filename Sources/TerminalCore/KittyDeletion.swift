// All coordinates in a Kitty delete request are one-based. A placement pin
// belongs to the complete page chain, including retained scrollback.
nonisolated struct KittyDeletion {
    enum Warning: UInt8 { case none, point, column, row, missingFrameID, unknownFrameImage }
    private enum Match {
        case visible(PagePosition), images(ClosedRange<UInt32>), z(Int32), column(UInt32)
        case position(PagePosition, column: UInt16?, z: Int32?)
    }

    let command: KittyDeleteCommand
    let access: KittyDeleteAccess
    private(set) var changed = false
    var warning = Warning.none

    static func warning(for command: KittyDeleteCommand) -> Warning {
        switch command.kind {
        case UInt8(ascii: "p"), UInt8(ascii: "q"): return command.x == 0 || command.y == 0 ? .point : .none
        case UInt8(ascii: "x"): return command.x == 0 ? .column : .none
        case UInt8(ascii: "y"): return command.y == 0 ? .row : .none
        case UInt8(ascii: "f"): return command.image_id == 0 && command.image_number == 0 ? .missingFrameID : .none
        default: return .none
        }
    }

    private var active: PagePosition {
        PagePosition.locate(edge: access.tail, distance: UInt(access.rows), fromEnd: true, dimensions: access.dimensions)!
    }

    private func point(x: UInt32, y: UInt32) -> PagePosition? {
        guard x < access.columns, y <= UInt16.max else { return nil }
        var pin = active
        guard pin.moveRows(UInt(y), dimensions: access.dimensions, forward: true) == 0,
              x < PageDimensions(pin.node!, offset: access.dimensions).columns else { return nil }
        pin.x = UInt16(x)
        return pin
    }

    private var store: KittyImageStore { access.images.pointee }

    private var placements: KittyPlacements { .init(access: store.placements) }

    private func discard(_ id: UInt32) -> Bool {
        store.table.pointee.discardUnused(id, budget: store.budget, allocator: store.allocator)
    }

    mutating func execute() {
        let reclaim = command.delete_images
        if warning == .none { select(reclaim: reclaim) }
        // A clear sweeps all unused data after removing orphans. Protocol
        // uppercase deletes reclaim only data selected by the request or cascade.
        if placements.orphans(reclaim: reclaim && command.kind != 0 ? store : nil) { changed = true }
        if command.kind == 0 { sweep(0...UInt32.max) }
    }

    private mutating func select(reclaim: Bool) {
        switch command.kind {
        case 0, UInt8(ascii: "a"): // Terminal clear or d=a/A. A clear also sweeps previously unplaced images.
            if store.placements.table.pointee.count != 0 { scan(.visible(active), reclaim: reclaim) }
        case UInt8(ascii: "i"):
            delete(image: command.image_id, placement: command.placement_id, reclaim: reclaim)
        case UInt8(ascii: "n"):
            if let image = store.resolve(0, number: command.image_number) { delete(image: image.pointee.id, placement: command.placement_id, reclaim: reclaim) }
        case UInt8(ascii: "f"):
            deleteFrame()
        case UInt8(ascii: "r"):
            if command.y != 0 && command.x <= command.y {
                let range = command.x...command.y
                scan(.images(range), reclaim: false)
                if reclaim { sweep(range) }
            }
        case UInt8(ascii: "z"):
            scan(.z(command.z), reclaim: reclaim)
        case UInt8(ascii: "x"):
            scan(.column(command.x - 1), reclaim: reclaim)
        case UInt8(ascii: "y"):
            if let target = point(x: 0, y: command.y - 1) {
                scan(.position(target, column: nil, z: nil), reclaim: reclaim)
            }
        case UInt8(ascii: "c"):
            if let cursor = point(x: UInt32(access.cursor_x), y: UInt32(access.cursor_y)) {
                scan(.position(cursor, column: cursor.x, z: nil), reclaim: reclaim)
            }
        case UInt8(ascii: "p"), UInt8(ascii: "q"):
            if let target = point(x: command.x - 1, y: command.y - 1) {
                scan(.position(target, column: target.x, z: command.kind == UInt8(ascii: "q") ? command.z : nil), reclaim: reclaim)
            }
        default: return
        }
    }

    private mutating func delete(image: UInt32, placement: UInt32, reclaim: Bool) {
        if placement == 0 {
            scan(.images(image...image), reclaim: false)
        } else {
            let slot = store.placements.table.pointee.index(of: .init(reference: UInt64(placement), image: image))
            guard slot >= 0 else { return }
            placements.remove(at: slot)
            changed = true
        }
        if reclaim && discard(image) { changed = true }
    }

    private mutating func deleteFrame() {
        guard let image = store.resolve(command.image_id, number: command.image_number) else {
            warning = .unknownFrameImage
            return
        }
        let id = image.pointee.id
        let count = image.pointee.frameCount
        if count == 1 {
            if command.delete_images { delete(image: id, placement: 0, reclaim: true) }
        } else {
            store.removeFrame(max(1, min(command.frame, count)), from: image)
        }
    }

    // Array-map removal swaps the tail into the deleted index. Traversing in
    // reverse keeps all yet-unvisited indices stable. Renew the borrowed view
    // after every removal.
    private mutating func sweep(_ range: ClosedRange<UInt32>) {
        var view = store.view
        var index = view.count
        while index > 0 {
            index -= 1
            let id = view.records[index].id
            guard range.contains(id), view.records[index].metadata >> 2 == 0 else { continue }
            if discard(id) { changed = true }
            view = store.view
        }
    }

    private mutating func scan(_ match: Match, reclaim: Bool) {
        let table = store.placements.table.pointee
        for slot in 0..<table.capacity where table.slots[slot] >= 0x80 {
            let id = table.keys[slot].image
            let record = table.values[slot]
            switch match {
            case .images(let range): guard range.contains(id) else { continue }
            case .z(let z): guard record.z == z && record.location.kind != PlacementABI.virtual else { continue }
            default: guard matchesGeometry(match, image: id, placement: record) else { continue }
            }
            placements.remove(at: slot)
            if reclaim { _ = discard(id) }
            changed = true
        }
    }

    private func matchesGeometry(_ match: Match, image id: UInt32, placement: KittyPlacementRecord) -> Bool {
        if case .position(_, _, let z?) = match, placement.z != z { return false }
        guard let tracked = placement.trackedPin?.pointee, !tracked.garbage else { return false }
        let pin = PagePosition(node: tracked.node?.assumingMemoryBound(to: ScreenPageLinks.self), y: tracked.y, x: tracked.x, garbage: false)
        if case .visible(let top) = match, top.rowDistance(to: pin, dimensions: access.dimensions) >= 0 { return true }
        let images = store.table.pointee
        let slot = images.index(of: id)
        guard slot >= 0 else { return false }
        let image = images.records[slot]
        let grid = KittyPlacementGeometry.layout(placement.sizing, image: .init(width: image.width, height: image.height), cell: access.cell).grid
        guard grid.cols > 0 && grid.rows > 0 else { return false }
        let right = min(UInt64(pin.x) + UInt64(grid.cols) - 1, UInt64(access.terminal_columns) - 1)
        switch match {
        case .column(let x): return x >= pin.x && x <= right
        case .visible(let top): return reaches(top)
        case .position(let target, let x, _): return (x == nil || (x! >= pin.x && x! <= right)) && reaches(target)
        default: return false
        }

        func reaches(_ target: PagePosition) -> Bool {
            let distance = pin.rowDistance(to: target, dimensions: access.dimensions)
            return distance >= 0 && distance < grid.rows
        }
    }
}
