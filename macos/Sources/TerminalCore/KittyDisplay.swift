/// Resolve the resident image, acquire its anchor and transfer it to the
/// placement table before asking the terminal to advance the cursor.
nonisolated extension KittyDisplay {
    func place(in state: KittyDisplayState, store: KittyImageStore) -> KittyDisplayResult {
        var result = KittyDisplayResult()
        func reject(_ message: StaticString) -> KittyDisplayResult {
            result.error_bytes = message.utf8Start
            result.error_count = message.utf8CodeUnitCount
            return result
        }

        guard image_id != 0 || image_number != 0 else { return reject("EINVAL: image ID or number required") }
        result.fields = .init(id: image_id, image_number: image_number, placement_id: placement_id, frame: 0)
        guard !virtual_placement || parent_id == 0 else { return reject("EINVAL: virtual placement cannot refer to a parent") }
        guard let image = store.resolve(image_id, number: image_number) else { return reject("ENOENT: image not found") }
        let resolved = image.pointee.id
        result.fields.id = resolved
        let cell = state.cell
        let sizing = KittyPlacementSizing(source: .init(x: x, y: y, width: width, height: height), offset: .init(x: x_offset, y: y_offset),
                                         grid: .init(cols: columns, rows: rows))
        let layout = KittyPlacementGeometry.layout(sizing, image: .init(width: image.pointee.width, height: image.pointee.height), cell: cell)
        var record = KittyPlacementRecord(location: .init(), x_offset: cell.width == 0 ? x_offset : layout.offset.x,
                                         y_offset: cell.height == 0 ? y_offset : layout.offset.y, source_x: x, source_y: y,
                                         source_width: width, source_height: height, columns: columns, rows: rows, z: z)
        let placements = KittyPlacements(access: store.placements)
        if virtual_placement {
            record.location.kind = PlacementABI.virtual
        } else if parent_id != 0 {
            let request = KittyParentRequest(parent: .init(reference: UInt64(parent_placement_id), image: parent_id),
                                            child: .init(reference: UInt64(placement_id), image: resolved), has_child: placement_id != 0)
            var parent = KittyPlacementKey()
            switch placements.parent(request, output: &parent) {
            case PlacementABI.found: break
            case PlacementABI.missingPlacement: return reject("ENOPARENT: parent placement not found")
            case PlacementABI.selfParent: return reject("EINVAL: placement cannot be its own parent")
            case PlacementABI.cycle: return reject("ECYCLE: parent chain creates a cycle")
            case PlacementABI.tooDeep: return reject("ETOODEEP: parent chain too deep")
            case PlacementABI.missingAncestor: return reject("ENOENT: parent chain ancestor not found")
            case PlacementABI.missingImage: return reject("ENOPARENT: parent image not found")
            default: preconditionFailure("Unknown Kitty parent status")
            }
            record.location.kind = PlacementABI.relative
            record.location.payload.relative = .init(parent: parent, horizontal_offset: horizontal_offset, vertical_offset: vertical_offset)
        } else {
            guard let pin = TrackedPins.create(store.placements.pins, state.pin_context) else {
                result.pin_failed = true
                return reject("EINVAL: failed to prepare terminal state")
            }
            let cursor = state.page_pin.pointee
            pin.pointee.node = cursor.node
            pin.pointee.y = cursor.y
            pin.pointee.x = cursor.x
            pin.pointee.garbage = cursor.garbage
            record.location.kind = PlacementABI.root
            record.location.payload.pin = pin
        }
        guard placements.insert(image: resolved, placement: placement_id, value: record, allocator: store.allocator) else {
            if let pin = record.trackedPin { TrackedPins.release(store.placements.pins, pin) }
            return reject("ENOMEM: out of memory")
        }
        if cursor_movement == 0, let pin = record.trackedPin {
            result.move_cursor = true
            result.move = KittyPlacementGeometry.cursorAfter(layout.grid, screen: state.screen, cursor: state.cursor,
                                                            pinnedColumn: UInt32(pin.pointee.x), margins: state.margins)
        }
        return result
    }
}
