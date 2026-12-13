// The terminal owns these records. Their pointers stay valid only until the
// next table mutation. The store owns pixels and frame descriptors.
nonisolated extension KittyResidentImage {
    var reservedBytes: UInt64 { data.byte_count + UInt64(animation?.pointee.frames.pixel_bytes ?? 0) }

    mutating func releasePixels(using allocator: KittyImageAllocator) {
        if let base = data.pixels, data.byte_count > 0 {
            allocator.releasePixels(.init(mutating: base), Int(data.byte_count))
        }
        if let animation {
            animation.pointee.frames.release(allocator: allocator)
            allocator.destroyAnimation(animation)
            self.animation = nil
        }
        data = .init()
    }

    mutating func complete(_ payload: KittyImageData, expected: UInt64) -> Bool {
        guard generation == expected, data.pixels == nil, data.byte_count == payload.byte_count else { return false }
        data = payload
        return true
    }
}

nonisolated extension ResidentImageView {
    var usage: KittyImageUsage {
        var result = KittyImageUsage()
        for image in UnsafeBufferPointer(start: records, count: count) {
            if image.data.pixels != nil {
                result.pixels += image.data.byte_count
            } else {
                result.pending += image.data.byte_count
            }
            if let animation = image.animation { result.pixels += UInt64(animation.pointee.frames.pixel_bytes) }
        }
        return result
    }
}

nonisolated extension KittyImageStore {
    var allocator: KittyImageAllocator { .init() }

    var view: ResidentImageView { .init(records: table.pointee.records, count: table.pointee.count) }

    @discardableResult
    func markChanged() -> UInt64 {
        let stamp = ImageResidency.nextGeneration()
        generation.pointee = stamp
        dirty.pointee = true
        return stamp
    }

    // Reserve map space before any eviction. Slot addresses can change both
    // on growth and on swap removal. Resolve the destination after both.
    func publish(_ incoming: KittyResidentImage) -> Bool {
        let bytes = incoming.data.byte_count
        guard bytes <= budget.pointee.limit else { return false }
        let existing = table.pointee.index(of: incoming.id)
        let old = existing < 0 ? 0 : table.pointee.records[existing].reservedBytes
        if existing < 0 {
            let needed = table.pointee.count + 1
            guard table.pointee.reserve(needed, allocator: allocator) else { return false }
        }
        guard reserve(replacing: old, with: bytes, preserving: incoming.id) else { return false }

        let slot = table.pointee.insertAssumingCapacity(incoming.id)
        let destination = table.pointee.records + slot
        if existing >= 0 {
            KittyPlacements(access: placements).remove(image: incoming.id)
            KittyPlacements(access: placements).orphans()
            destination.pointee.releasePixels(using: allocator)
        }
        var image = incoming
        image.metadata &= 3
        image.generation = markChanged()
        image.transmission = image.generation
        destination.pointee = image
        table.pointee.setAnimated(image.animation != nil, at: slot)
        return true
    }

    func reserve(replacing old: UInt64, with new: UInt64, preserving id: UInt32) -> Bool {
        guard let bytes = ImageResidency.evictionBytes(used: budget.pointee.reserved, limit: budget.pointee.limit,
                                                       replacing: old, with: new),
              bytes == 0 || evict(bytes: bytes, preserving: id) else { return false }
        budget.pointee.reserved = budget.pointee.reserved - old + new
        return true
    }

    func evict(bytes: UInt64, preserving id: UInt32?) -> Bool {
        let before = table.pointee.count
        let enough = ImageResidency.evict(bytes: bytes, excluding: id, view: { view }, remove: { victim in
            KittyPlacements(access: placements).remove(image: victim)
            let slot = table.pointee.index(of: victim)
            let image = table.pointee.records + slot
            let freed = image.pointee.reservedBytes
            image.pointee.releasePixels(using: allocator)
            _ = table.pointee.remove(victim)
            budget.pointee.reserved -= freed
            return freed
        })
        if before != table.pointee.count {
            KittyPlacements(access: placements).orphans()
            _ = markChanged()
        }
        return enough
    }
}

nonisolated extension KittyResidentImages {
    @discardableResult
    mutating func discardUnused(_ id: UInt32, budget: UnsafeMutablePointer<ImageBudget>, allocator: KittyImageAllocator) -> Bool {
        let slot = index(of: id)
        guard slot >= 0, records[slot].metadata >> 2 == 0 else { return false }
        budget.pointee.reserved -= records[slot].reservedBytes
        records[slot].releasePixels(using: allocator)
        return remove(id)
    }

    mutating func releaseContents(allocator: KittyImageAllocator) {
        for index in 0..<count { records[index].releasePixels(using: allocator) }
        release(allocator: allocator)
    }
}

nonisolated extension KittyResidentImage {
    var frameCount: UInt32 { UInt32(animation?.pointee.frames.count ?? 0) + 1 }

    func framePixels(_ number: UInt32) -> UnsafeMutablePointer<UInt8>? {
        if number == 1 { return .init(mutating: data.pixels) }
        guard number >= 2, let frames = animation?.pointee.frames, Int(number - 2) < frames.count else { return nil }
        return frames.entries[Int(number - 2)].pixels
    }

    // These tags are shared with the Kitty transmission decoder. Stored
    // images have already been decoded to grayscale, grayscale/alpha, RGB or RGBA.
    enum Format: UInt8 { case rgb, rgba, png, grayAlpha, gray }

    var pixelLayout: UInt8? {
        switch Format(rawValue: format) {
        case .rgb: PixelLayout.rgb
        case .rgba: PixelLayout.rgba
        case .grayAlpha: PixelLayout.grayAlpha
        case .gray: PixelLayout.gray
        default: nil
        }
    }

    private var rgbaSize: UInt64? {
        guard let layout = pixelLayout else { return nil }
        let channels = UInt64(layout) // the four canonical layouts are numbered by channel count
        guard data.byte_count % channels == 0 else { return nil }
        let (size, overflow) = (data.byte_count / channels).multipliedReportingOverflow(by: 4)
        return overflow ? nil : size
    }

    func rgbaGrowth(limit: UInt64) -> UInt64? {
        if format == Format.rgba.rawValue || data.pixels == nil { return 0 }
        guard let size = rgbaSize else { return nil }
        let extra = size - data.byte_count
        guard extra <= limit, reservedBytes <= limit - extra else { return nil }
        return extra
    }

    func copyRGBA(using allocator: KittyImageAllocator) -> KittyImageData? {
        guard let layout = pixelLayout, let source = data.pixels, let size = rgbaSize,
              let length = Int(exactly: size), let output = allocator.pixels(length) else { return nil }
        PixelCompositor.rgba(output: output, input: source, pixels: length / 4, format: layout)
        return .init(pixels: UnsafePointer(output), byte_count: size)
    }
}

nonisolated extension KittyImageStore {
    func resolve(_ id: UInt32, number: UInt32) -> UnsafeMutablePointer<KittyResidentImage>? {
        let index = id == 0 ? ImageResidency.newest(in: view, number: number) ?? -1 : table.pointee.index(of: id)
        return index < 0 ? nil : table.pointee.records + index
    }

    func convertToRGBA(_ source: UnsafeMutablePointer<KittyResidentImage>) -> UnsafeMutablePointer<KittyResidentImage>? {
        let original = source.pointee
        if original.format == KittyResidentImage.Format.rgba.rawValue || original.data.pixels == nil { return source }
        guard let growth = original.rgbaGrowth(limit: budget.pointee.limit), let pixels = original.copyRGBA(using: allocator) else { return nil }
        let oldSize = original.reservedBytes
        guard reserve(replacing: oldSize, with: oldSize + growth, preserving: original.id) else {
            if pixels.byte_count > 0 { allocator.releasePixels(.init(mutating: pixels.pixels), Int(pixels.byte_count)) }
            return nil
        }
        let stored = table.pointee.records + table.pointee.index(of: original.id)
        if original.data.byte_count > 0 {
            allocator.releasePixels(.init(mutating: original.data.pixels), Int(original.data.byte_count))
        }
        stored.pointee.data = pixels
        stored.pointee.format = KittyResidentImage.Format.rgba.rawValue
        stored.pointee.generation = markChanged()
        return stored
    }
}

nonisolated extension KittyImageStore {
    func removeFrame(_ number: UInt32, from target: UnsafeMutablePointer<KittyResidentImage>) {
        let animation = target.pointee.animation!
        let data = target.pointee.data
        var root = KittyStoredFrame(pixels: .init(mutating: data.pixels), byte_count: Int(bitPattern: UInt(data.byte_count)),
                                   gap_ms: animation.pointee.playback.root_gap_ms)
        let change = animation.pointee.frames.remove(number, root: &root, playback: &animation.pointee.playback,
                                                    allocator: allocator)
        if number == 1 { target.pointee.data = .init(pixels: root.pixels, byte_count: UInt64(root.byte_count)) }
        budget.pointee.reserved -= UInt64(bitPattern: Int64(change.released_bytes))
        let stamp = markChanged()
        if change.changed { target.pointee.generation = stamp }
    }
}
