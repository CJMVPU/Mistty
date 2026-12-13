import Darwin
import Synchronization

/// A Kitty capture and the renderer can retain the same immutable CPU generation on different threads.
nonisolated enum TerminalImagePixels {
    static func rgba(copying pixels: RenderImagePixels, allocate: (Int) -> UnsafeMutableRawPointer? = { malloc($0) }) -> RenderImagePixels? {
        let (count, tooMany) = Int(pixels.width).multipliedReportingOverflow(by: Int(pixels.height))
        let (bytes, overflow) = count.multipliedReportingOverflow(by: 4)
        guard !tooMany, !overflow, let input = pixels.data, let storage = allocate(max(1, bytes)) else { return nil }
        PixelCompositor.rgba(output: storage, input: input, pixels: count, format: pixels.pixel_format)
        return .init(data: storage.bindMemory(to: UInt8.self, capacity: bytes), owner: nil, width: pixels.width,
                     height: pixels.height, pixel_format: PixelLayout.rgba)
    }

    static func prepare(_ pixels: inout RenderImagePixels, allocate: (Int) -> UnsafeMutableRawPointer? = { malloc($0) }) -> Bool {
        if pixels.pixel_format == PixelLayout.rgba { return true }
        guard let replacement = rgba(copying: pixels, allocate: allocate) else { return false }
        release(pixels)
        pixels = replacement
        return true
    }

    static func share(_ pixels: inout RenderImagePixels, allocate: (Int) -> UnsafeMutableRawPointer? = { malloc($0) }) -> Bool {
        if let owner = pixels.owner {
            owner.assumingMemoryBound(to: Atomic<UInt>.self).pointee.wrappingAdd(1, ordering: .relaxed)
        } else {
            guard let owner = allocate(MemoryLayout<Atomic<UInt>>.stride) else { return false }
            owner.bindMemory(to: Atomic<UInt>.self, capacity: 1).initialize(to: .init(2))
            pixels.owner = owner
        }
        return true
    }

    static func release(_ pixels: RenderImagePixels) {
        if let owner = pixels.owner {
            let references = owner.assumingMemoryBound(to: Atomic<UInt>.self)
            guard references.pointee.wrappingSubtract(1, ordering: .acquiringAndReleasing).oldValue == 1 else { return }
            references.deinitialize(count: 1)
            free(owner)
        }
        free(pixels.data)
    }
}

nonisolated enum TerminalImageCapture {
    static func adopt(live: RenderImageSlots, incoming: RenderImageSlots) {
        for index in 0..<incoming.capacity where incoming.occupied[index] == 0x80 {
            guard let previous = live.entry(incoming.keys[index]), !previous.pointee.image.unloading,
                  previous.pointee.generation == incoming.entries[index].generation else { continue }
            swap(&incoming.entries[index].image, &previous.pointee.image)
        }
    }

    static func capture(_ placements: UnsafeBufferPointer<RenderCapturePlacement>, from cache: inout RenderImageSlots, into result: inout RenderImageSlots,
                        allocate: (Int) -> UnsafeMutableRawPointer? = { malloc($0) }) -> Bool {
        var last: UInt32?
        var committed = false
        defer {
            for index in 0..<cache.capacity where cache.occupied[index] == 0x80 {
                if !committed || cache.entries[index].image.capture_selected {
                    cache.entries[index].image.capture_selected = false
                } else {
                    withUnsafeMutablePointer(to: &cache.entries[index].image) { TerminalImageTexture(record: $0).replace(with: nil) }
                    cache.erase(at: index)
                }
            }
            if !committed { result.release() }
        }
        for placement in placements {
            let id = placement.image_id
            if id == last { continue }
            last = id
            guard let entry = cache.entry(id), !entry.pointee.image.unloading, !entry.pointee.image.capture_selected else { continue }
            precondition(entry.pointee.image.pending.data != nil && entry.pointee.image.pending.pixel_format == PixelLayout.rgba)
            guard TerminalImagePixels.share(&entry.pointee.image.pending, allocate: allocate) else { return false }
            var value = RenderImageEntry()
            value.generation = entry.pointee.generation
            value.image.pending = entry.pointee.image.pending
            guard result.insert(id, value, allocate: allocate) else { TerminalImagePixels.release(value.image.pending); return false }
            entry.pointee.image.capture_selected = true
        }
        committed = true
        return true
    }
}
