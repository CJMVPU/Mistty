nonisolated extension KittyPlacementTable {
    /// An unnamed reference chooses the smallest key, with external names
    /// preceding internal IDs. Slot order alone cannot select a stable parent.
    private func select(image: UInt32, virtualOnly: Bool) -> Int {
        var selected = -1
        for slot in 0..<capacity where slots[slot] & 0x80 != 0 {
            let key = keys[slot]
            if key.image != image || (virtualOnly && values[slot].location.kind != PlacementABI.virtual) { continue }
            if selected < 0 || key.reference < keys[selected].reference { selected = slot }
        }
        return selected
    }

    func parent(_ request: KittyParentRequest, output: inout KittyPlacementKey) -> UInt8 {
        let key = request.parent
        var slot = key.reference == 0 ? select(image: key.image, virtualOnly: false) : index(of: key)
        guard slot >= 0 else { return PlacementABI.missingPlacement }
        output = keys[slot]
        func isChild(_ key: KittyPlacementKey) -> Bool {
            request.has_child && request.child.image == key.image && request.child.reference == key.reference
        }
        if isChild(output) { return PlacementABI.selfParent }
        for _ in 1..<PlacementABI.depth {
            let link = values[slot]
            if link.location.kind != PlacementABI.relative { return PlacementABI.found }
            if isChild(link.location.payload.relative.parent) { return PlacementABI.cycle }
            slot = index(of: link.location.payload.relative.parent)
            if slot < 0 { return PlacementABI.missingAncestor }
        }
        return values[slot].location.kind == PlacementABI.relative ? PlacementABI.tooDeep : PlacementABI.found
    }

    func root(_ key: inout KittyPlacementKey, offset: inout KittyPlacementOffset) -> Int {
        for _ in 0..<PlacementABI.depth {
            let slot = index(of: key)
            guard slot >= 0 else { return -1 }
            let link = values[slot]
            if link.location.kind != PlacementABI.relative { return slot }
            offset.horizontal = Int32(clamping: Int64(offset.horizontal) + Int64(link.location.payload.relative.horizontal_offset))
            offset.vertical = Int32(clamping: Int64(offset.vertical) + Int64(link.location.payload.relative.vertical_offset))
            key = link.location.payload.relative.parent
        }
        return -1
    }

    func placeholder(_ key: inout KittyPlacementKey) -> Int {
        if key.reference != 0 {
            let slot = index(of: key)
            return slot >= 0 && values[slot].location.kind == PlacementABI.virtual ? slot : -1
        }
        let slot = select(image: key.image, virtualOnly: true)
        if slot >= 0 { key = keys[slot] }
        return slot
    }
}

nonisolated extension KittyPlacements {
    func parent(_ request: KittyParentRequest, output: inout KittyPlacementKey) -> UInt8 {
        reap()
        guard access.images.pointee.index(of: request.parent.image) >= 0 else { return PlacementABI.missingImage }
        return access.table.pointee.parent(request, output: &output)
    }
}
