// Page-local IDs index relocatable item records. The owning value type supplies
// equality and optional destruction, including hyperlinks whose strings live
// in a separate page arena. No pointer is retained after an operation.
nonisolated protocol PageReferenceValues {
    var stride: Int { get }
    var metadataOffset: Int { get }
    var valueOffset: Int { get }
    var valueBytes: Int { get }
    func hash(_ key: UnsafeRawPointer) -> UInt64
    func equals(_ key: UnsafeRawPointer, _ resident: UnsafeRawPointer) -> Bool
    func discard(_ key: UnsafeRawPointer)
}

nonisolated enum PageReferenceCounts {
    static func use(_ references: UnsafeMutablePointer<UInt16>, _ count: UInt16) {
        precondition(references.pointee > 0)
        references.pointee += count
    }
    static func release(_ ledger: UnsafeMutablePointer<PageReferenceLedger>, _ references: UnsafeMutablePointer<UInt16>, _ count: UInt16) {
        references.pointee -= count
        if references.pointee == 0 { ledger.pointee.living -= 1 }
    }
}

nonisolated struct PageReferenceTable<Values: PageReferenceValues> {
    let storage: PageReferenceStorage
    let bounds: PageReferenceBounds
    let values: Values
    let ledger: UnsafeMutablePointer<PageReferenceLedger>

    private var histogram: UnsafeMutablePointer<UInt16> {
        // The fixed 32-entry array is the first field of the C ledger.
        UnsafeMutableRawPointer(ledger).assumingMemoryBound(to: UInt16.self)
    }

    private func item(_ id: UInt16) -> UnsafeMutableRawPointer {
        storage.items + Int(id) * values.stride
    }

    private func metadata(_ id: UInt16) -> UnsafeMutablePointer<PageReferenceItem> {
        (item(id) + values.metadataOffset).assumingMemoryBound(to: PageReferenceItem.self)
    }

    private func value(_ id: UInt16) -> UnsafeMutableRawPointer {
        item(id) + values.valueOffset
    }

    func find(_ needle: UnsafeRawPointer, hash: UInt64) -> UInt16 {
        find(hash: hash) { values.equals(needle, $0) }
    }

    func find(hash: UInt64, matching: (UnsafeRawPointer) -> Bool) -> UInt16 {
        guard bounds.capacity > 0 else { return 0 }
        var bucket = UInt16(truncatingIfNeeded: hash) & bounds.mask
        for distance in 0...ledger.pointee.maximum_distance {
            let id = storage.table[Int(bucket)]
            guard id != 0 else { break }
            let entry = metadata(id).pointee
            guard entry.distance >= distance else { break }
            if entry.distance == distance, entry.references > 0, matching(value(id)) {
                return id
            }
            bucket = (bucket &+ 1) & bounds.mask
        }
        return 0
    }

    func add(_ needle: UnsafeRawPointer, preferred: UInt16) -> Int32 {
        if preferred != 0, preferred < ledger.pointee.next_id {
            let entry = metadata(preferred)
            if entry.pointee.references == 0 {
                let hash = values.hash(needle)
                let live = find(needle, hash: hash)
                if live != 0 { return retain(live, discarding: needle) }
                guard histogram[31] == 0 else { return -1 }
                remove(preferred)
                let chosen = insert(needle, hash: hash, proposed: preferred)
                return chosen == preferred ? 0 : Int32(chosen)
            }
            if values.equals(needle, value(preferred)) {
                _ = retain(preferred, discarding: needle)
                return 0
            }
        }
        while ledger.pointee.next_id > 1 {
            let last = ledger.pointee.next_id - 1
            guard metadata(last).pointee.references == 0 else { break }
            ledger.pointee.next_id = last
            remove(last)
        }

        let hash = bounds.capacity > 0 ? values.hash(needle) : 0
        let live = find(needle, hash: hash)
        if live != 0 { return retain(live, discarding: needle) }
        guard histogram[31] == 0 else { return -1 }
        let proposed = ledger.pointee.next_id
        guard proposed < bounds.capacity else {
            return ledger.pointee.living < Int(bounds.capacity) * 9 / 10 ? -2 : -1
        }
        let chosen = insert(needle, hash: hash, proposed: proposed)
        if chosen == proposed { ledger.pointee.next_id = proposed + 1 }
        return Int32(chosen)
    }

    func retain(_ id: UInt16, count: UInt16) {
        PageReferenceCounts.use(&metadata(id).pointee.references, count)
    }

    func release(_ id: UInt16, count: UInt16) {
        let entry = metadata(id)
        PageReferenceCounts.release(ledger, &entry.pointee.references, count)
    }

    private func retain(_ id: UInt16, discarding needle: UnsafeRawPointer) -> Int32 {
        values.discard(needle)
        metadata(id).pointee.references += 1
        return Int32(id)
    }

    private func remove(_ id: UInt16) {
        let entry = metadata(id)
        var hole = entry.pointee.bucket
        // A previously reused slot may already have no bucket. At maximum
        // table capacity 0xffff is also a valid bucket, so check its occupant.
        guard hole <= bounds.mask, storage.table[Int(hole)] == id else { return }
        values.discard(value(id))
        histogram[Int(entry.pointee.distance)] -= 1
        entry.pointee = PageReferenceItem(bucket: .max, distance: 0, references: 0)

        var next = (hole &+ 1) & bounds.mask
        while storage.table[Int(next)] != 0 {
            let following = storage.table[Int(next)]
            let entry = metadata(following)
            let distance = entry.pointee.distance
            if distance == 0 { break }
            entry.pointee.bucket = hole
            entry.pointee.distance = distance - 1
            histogram[Int(distance)] -= 1
            histogram[Int(distance - 1)] += 1
            storage.table[Int(hole)] = following
            hole = next
            next = (hole &+ 1) & bounds.mask
        }
        storage.table[Int(hole)] = 0
        while ledger.pointee.maximum_distance > 0, histogram[Int(ledger.pointee.maximum_distance)] == 0 {
            ledger.pointee.maximum_distance -= 1
        }
    }

    private func insert(_ needle: UnsafeRawPointer, hash: UInt64, proposed: UInt16) -> UInt16 {
        var bucket = UInt16(truncatingIfNeeded: hash) & bounds.mask
        var held = proposed
        var chosen = proposed
        var distance: UInt16 = 0
        var fresh = PageReferenceItem(bucket: 0, distance: 0, references: 1)

        // The new value stays out of page storage until probing chooses its ID.
        // Displaced live items keep their IDs, preserving every existing cell.
        while true {
            let other = storage.table[Int(bucket)]
            var displaced: UInt16 = 0
            var otherDistance: UInt16 = 0
            if other != 0 {
                let entry = metadata(other)
                let prior = entry.pointee
                if prior.references == 0 {
                    values.discard(value(other))
                    histogram[Int(prior.distance)] -= 1
                    entry.pointee = PageReferenceItem(bucket: .max, distance: 0, references: 0)
                    chosen = min(other, proposed)
                } else {
                    let references: UInt16 = held == proposed ? 0 : metadata(held).pointee.references
                    if prior.distance > distance || (prior.distance == distance && prior.references >= references) {
                        distance += 1
                        bucket = (bucket &+ 1) & bounds.mask
                        continue
                    }
                    displaced = other
                    otherDistance = prior.distance
                    histogram[Int(otherDistance)] -= 1
                }
            }
            storage.table[Int(bucket)] = held
            if held == proposed {
                fresh.bucket = bucket
                fresh.distance = distance
            } else {
                let entry = metadata(held)
                entry.pointee.bucket = bucket
                entry.pointee.distance = distance
            }
            histogram[Int(distance)] += 1
            ledger.pointee.maximum_distance = max(ledger.pointee.maximum_distance, distance)
            if displaced == 0 { break }
            held = displaced
            distance = otherDistance + 1
            bucket = (bucket &+ 1) & bounds.mask
        }
        storage.table[Int(fresh.bucket)] = chosen
        value(chosen).copyMemory(from: needle, byteCount: values.valueBytes)
        metadata(chosen).pointee = fresh
        ledger.pointee.living += 1
        return chosen
    }
}
