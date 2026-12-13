#if !MISTTY_REPLAY
import Metal
#endif
import Darwin
import OSLog

/// IO captures and the live renderer each own one table. Only immutable pixel generations are shared between them.
nonisolated extension RenderImageSlots {
    private func position(_ id: UInt32) -> Int {
        let mask = capacity - 1
        var index = Int((UInt64(id) &* 0x9e3779b97f4a7c15) >> (capacity.leadingZeroBitCount + 1))
        var available = -1
        while occupied[index] != 0 {
            if occupied[index] == 1 {
                if available < 0 { available = index }
            } else if keys[index] == id { return index }
            index = (index + 1) & mask
        }
        return available >= 0 ? available : index
    }

    func entry(_ id: UInt32) -> UnsafeMutablePointer<RenderImageEntry>? {
        guard count != 0 else { return nil }
        let slot = position(id)
        return occupied[slot] == 0x80 ? entries + slot : nil
    }

    private mutating func reserve(allocate: (Int) -> UnsafeMutableRawPointer?) -> Bool {
        if capacity > 0 && count + removed < capacity - capacity / 4 { return true }
        let grow = count >= capacity / 2
        let (doubled, tooLarge) = capacity.multipliedReportingOverflow(by: grow ? 2 : 1)
        let next = max(8, doubled)
        let (bytes, overflow) = next.multipliedReportingOverflow(by: MemoryLayout<RenderImageEntry>.stride + MemoryLayout<UInt32>.stride + 1)
        guard !tooLarge, !overflow, let buffer = allocate(bytes) else { return false }
        let values = buffer.bindMemory(to: RenderImageEntry.self, capacity: next)
        let ids = (buffer + next * MemoryLayout<RenderImageEntry>.stride).bindMemory(to: UInt32.self, capacity: next)
        let metadata = UnsafeMutableRawPointer(ids + next).bindMemory(to: UInt8.self, capacity: next)
        metadata.initialize(repeating: 0, count: next)
        let replacement = RenderImageSlots(occupied: metadata, keys: ids, entries: values, capacity: next, count: count, removed: 0)
        for i in 0..<capacity where occupied[i] == 0x80 {
            let target = replacement.position(keys[i])
            replacement.occupied[target] = 0x80
            replacement.keys[target] = keys[i]
            (replacement.entries + target).moveInitialize(from: entries + i, count: 1)
        }
        free(entries)
        self = replacement
        return true
    }

    mutating func insert(_ id: UInt32, _ value: RenderImageEntry, allocate: (Int) -> UnsafeMutableRawPointer?) -> Bool {
        guard reserve(allocate: allocate) else { return false }
        let slot = position(id)
        precondition(occupied[slot] != 0x80)
        if occupied[slot] == 1 { removed -= 1 }
        occupied[slot] = 0x80
        keys[slot] = id
        (entries + slot).initialize(to: value)
        count += 1
        return true
    }

    mutating func erase(at slot: Int) {
        (entries + slot).deinitialize(count: 1)
        occupied[slot] = 1
        count -= 1
        removed += 1
    }

    mutating func release() {
        for index in 0..<capacity where occupied[index] == 0x80 {
            withUnsafeMutablePointer(to: &entries[index].image) { TerminalImageTexture(record: $0).replace(with: nil) }
            (entries + index).deinitialize(count: 1)
        }
        free(entries)
        self = .init()
    }

    mutating func prepare(_ image: KittyResidentImage) -> Bool {
        if let current = entry(image.id), current.pointee.generation == image.generation && !current.pointee.image.unloading { return true }
        let index = image.animation?.pointee.playback.current_index ?? 0
        guard index < UInt32.max, let source = image.framePixels(index + 1), let layout = image.pixelLayout else { return false }
        return prepare(image.id, generation: image.generation, source: .init(data: source, owner: nil, width: image.width,
                                                                              height: image.height, pixel_format: layout))
    }

    mutating func prepare(_ id: UInt32, generation: UInt64, source: RenderImagePixels,
                          allocate: (Int) -> UnsafeMutableRawPointer? = { malloc($0) }) -> Bool {
        let old = entry(id)
        if let old, old.pointee.generation == generation && !old.pointee.image.unloading { return true }
        guard var pixels = TerminalImagePixels.rgba(copying: source, allocate: allocate) else {
            old?.pointee.image.unloading = true
            return false
        }
        if let old {
            withUnsafeMutablePointer(to: &old.pointee.image) { TerminalImageTexture(record: $0).replace(with: &pixels) }
            old.pointee.generation = generation
            return true
        }
        var value = RenderImageEntry()
        value.generation = generation
        value.image.pending = pixels
        guard insert(id, value, allocate: allocate) else { TerminalImagePixels.release(pixels); return false }
        return true
    }

    #if !MISTTY_REPLAY
    mutating func upload(device: any MTLDevice) -> Bool {
        var success = true
        for index in 0..<capacity where occupied[index] == 0x80 {
            let result = withUnsafeMutablePointer(to: &entries[index].image) { TerminalImageTexture(record: $0).sync(device: device) }
            switch result {
            case RenderImageStatus.remove: erase(at: index)
            case RenderImageStatus.keep: break
            default:
                let id = keys[index]
                Logger(subsystem: "Mistty", category: "renderer_image").warning("Failed to upload image \(id) with status \(String(describing: result))")
                success = false
            }
        }
        return success
    }
    #endif
}
