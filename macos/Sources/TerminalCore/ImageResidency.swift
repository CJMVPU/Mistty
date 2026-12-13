import Synchronization

/// Storage may be under memory pressure when eviction runs. Borrow bounded
/// scratch space and visit the image map in batches without retaining any
/// pixel or placement pointers across a removal.
nonisolated enum ImageResidency {
    // Stamps are shared by every screen and session, including newly reset
    // stores. The renderer can use a stamp as a process-wide cache key.
    private static let generation = Atomic<UInt64>(0)

    static func nextGeneration() -> UInt64 {
        generation.wrappingAdd(1, ordering: .relaxed).newValue
    }

    static func evictionBytes(used: UInt64, limit: UInt64, replacing old: UInt64, with new: UInt64) -> UInt64? {
        guard old <= used, new <= limit else { return nil }
        let retained = used - old
        let available = limit - new
        return retained > available ? retained - available : 0
    }

    static func newest(in view: ResidentImageView, number: UInt32) -> Int? {
        var newest: Int?
        var age: UInt64 = 0
        for index in 0..<view.count {
            let image = view.records[index]
            guard image.number == number else { continue }
            let transmission = image.transmission
            if newest == nil || transmission > age {
                newest = index
                age = transmission
            }
        }
        return newest
    }

    private struct ResidentImage {
        let id: UInt32
        let transmission: UInt64
        let priority: UInt8
    }

    private static func visit(_ view: ResidentImageView, _ body: (ResidentImage) -> Void) {
        for index in 0..<view.count {
            let image = view.records[index]
            let flags = image.metadata
            let priority: UInt8 = (flags >> 2 == 0 ? 0 : 2) + (flags & 1 == 0 ? 1 : 0)
            body(.init(id: image.id, transmission: image.transmission, priority: priority))
        }
    }

    private static func precedes(_ lhs: ResidentImage, _ rhs: ResidentImage) -> Bool {
        if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
        if lhs.transmission != rhs.transmission { return lhs.transmission < rhs.transmission }
        return lhs.id < rhs.id
    }

    static func evict(
        bytes: UInt64, excluding protectedID: UInt32?, view: () -> ResidentImageView, remove: (UInt32) -> UInt64
    ) -> Bool {
        if bytes == 0 { return true }
        var first: ResidentImage?
        visit(view()) { image in
            if image.id != protectedID && (first == nil || Self.precedes(image, first!)) { first = image }
        }
        guard let first else { return false }
        let freed = remove(first.id)
        if freed >= bytes { return true }
        var remaining = bytes - freed

        // A single eviction is common when transmitting a replacement. On a
        // deeper trim collect the next ordered victims in one traversal.
        return withUnsafeTemporaryAllocation(of: ResidentImage.self, capacity: 32) { victims in
            while true {
                var count = 0
                visit(view()) { image in
                    guard image.id != protectedID else { return }
                    if count == victims.count && !Self.precedes(image, victims[count - 1]) { return }
                    var position = min(count, victims.count - 1)
                    while position > 0 && Self.precedes(image, victims[position - 1]) {
                        victims[position] = victims[position - 1]
                        position -= 1
                    }
                    victims[position] = image
                    count = min(count + 1, victims.count)
                }
                for index in 0..<count {
                    let freed = remove(victims[index].id)
                    if freed >= remaining { return true }
                    remaining -= freed
                }
                if count < victims.count { return false }
            }
        }
    }
}
