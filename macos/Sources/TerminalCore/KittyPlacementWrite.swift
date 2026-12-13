nonisolated extension KittyPlacementRecord {
    var trackedPin: PinSlot? { location.kind == PlacementABI.root ? location.payload.pin : nil }
}

nonisolated struct KittyPlacements {
    let access: KittyPlacementAccess
    private var table: UnsafeMutablePointer<KittyPlacementTable> { access.table }

    func changed() {
        access.dirty.pointee = true
        access.generation.pointee = ImageResidency.nextGeneration()
    }

    private func resident(_ id: UInt32) -> UnsafeMutablePointer<KittyResidentImage> {
        let images = access.images.pointee
        let index = images.index(of: id)
        precondition(index >= 0)
        return images.records + index
    }

    private func untrack(_ record: KittyPlacementRecord) {
        guard let pin = record.trackedPin else { return }
        assert(pin != access.viewport_slot.pointee)
        TrackedPins.releaseOwned(access.pins, pin)
    }

    // Each reference occupies a unit above the image's two low flag bits.
    private static let reference: UInt32 = 4

    func remove(at slot: Int, image: UnsafeMutablePointer<KittyResidentImage>? = nil) {
        let state = table.pointee
        untrack(state.values[slot])
        let image = image ?? resident(state.keys[slot].image)
        precondition(image.pointee.metadata >= Self.reference)
        image.pointee.metadata -= Self.reference
        table.pointee.remove(at: slot)
    }

    func remove(image id: UInt32) {
        let state = table.pointee
        guard state.count != 0 else { return }
        let image = resident(id)
        for slot in 0..<state.capacity where state.slots[slot] >= 0x80 && state.keys[slot].image == id {
            remove(at: slot, image: image)
        }
    }

    /// Screen teardown releases all image data immediately after its placements.
    func clear() {
        let state = table.pointee
        for slot in 0..<state.capacity where state.slots[slot] >= 0x80 { untrack(state.values[slot]) }
        table.pointee.clear()
    }

    @discardableResult
    func orphans(reclaim store: KittyImageStore? = nil) -> Bool {
        let state = table.pointee
        guard state.count != 0 else { return false }
        var changed = false
        while true {
            var removed = false
            for slot in 0..<state.capacity where state.slots[slot] >= 0x80 {
                let location = state.values[slot].location
                guard location.kind == PlacementABI.relative, table.pointee.index(of: location.payload.relative.parent) < 0 else { continue }
                let image = state.keys[slot].image
                remove(at: slot)
                if let store { _ = store.table.pointee.discardUnused(image, budget: store.budget, allocator: store.allocator) }
                removed = true
            }
            if !removed { return changed }
            changed = true
        }
    }

    func reap() {
        let state = table.pointee
        guard state.count != 0 else { return }
        // Placement removal preserves physical slots and never moves images.
        var last: UnsafeMutablePointer<KittyResidentImage>?
        for slot in 0..<state.capacity where state.slots[slot] >= 0x80 {
            guard state.values[slot].trackedPin?.pointee.garbage == true else { continue }
            let id = state.keys[slot].image
            if last?.pointee.id != id { last = resident(id) }
            remove(at: slot, image: last)
        }
        if last != nil {
            orphans()
            changed()
        }
    }

    func insert(image: UInt32, placement: UInt32, value: KittyPlacementRecord, allocator: KittyImageAllocator) -> Bool {
        assert(access.images.pointee.index(of: image) >= 0)
        reap()
        let reference: UInt64
        if placement == 0 {
            reference = (1 << 32) | UInt64(access.next_internal.pointee)
            access.next_internal.pointee &+= 1
        } else {
            reference = UInt64(placement)
        }
        guard let slot = table.pointee.getOrPut(.init(reference: reference, image: image), allocator: allocator) else { return false }
        if slot.existing {
            untrack(table.pointee.values[slot.index])
        } else {
            let record = resident(image)
            let (updated, overflow) = record.pointee.metadata.addingReportingOverflow(Self.reference)
            if overflow {
                table.pointee.remove(at: slot.index)
                return false
            }
            record.pointee.metadata = updated
        }
        table.pointee.values[slot.index] = value
        changed()
        return true
    }
}

nonisolated extension KittyPlacementAccess {
    func destroy(allocator: KittyImageAllocator) {
        KittyPlacements(access: self).clear()
        table.pointee.release(allocator: allocator)
        images.pointee.releaseContents(allocator: allocator)
    }
}
