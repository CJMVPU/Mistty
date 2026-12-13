// The screen owns both stable slots. Reselecting a tracked range may reuse
// either slot, including in reverse order.
nonisolated extension TrackedSelection {
    mutating func replace(with next: Self, in store: PinStore) {
        let previous = self
        self = next
        if let first = previous.start, first != next.start && first != next.end { TrackedPins.release(store, first) }
        if let last = previous.end, last != previous.start && last != next.start && last != next.end { TrackedPins.release(store, last) }
    }

    mutating func track(
        from start: PagePosition, to end: PagePosition, in store: PinStore, rectangle: Bool,
        create: () -> PinSlot?
    ) -> Bool {
        guard let first = create() else { return false }
        guard let last = create() else {
            TrackedPins.release(store, first)
            return false
        }
        first.pointee.setPosition(start)
        last.pointee.setPosition(end)
        replace(with: Self(start: first, end: last, rectangle: rectangle), in: store)
        return true
    }
}

nonisolated extension TrackedPinSlot {
    mutating func setPosition(_ position: PagePosition) {
        node = position.node.map(UnsafeMutableRawPointer.init)
        y = position.y
        x = position.x
        garbage = position.garbage
    }
}
