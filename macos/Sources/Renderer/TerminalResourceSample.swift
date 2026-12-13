import Metal

nonisolated struct TerminalRendererResources: Sendable, Codable {
    var gridID: UInt64 = 0
    var cpuGrayscaleBytes: UInt64 = 0
    var cpuColorBytes: UInt64 = 0
    var cpuNodeBytes: UInt64 = 0
    var codepointEntries: UInt64 = 0
    var codepointCapacity: UInt64 = 0
    var glyphEntries: UInt64 = 0
    var glyphCapacity: UInt64 = 0
    var gpuTexelBytes: UInt64 = 0
    var gpuAllocatedBytes: UInt64 = 0
    var gpuTextureCount: UInt64 = 0
    var gpuQueueCount: UInt64 = 0
    var cpuImagePendingBytes: UInt64 = 0
    var cpuBackgroundPendingBytes: UInt64 = 0
    var cpuBackgroundLoadPeakBytes: UInt64 = 0
    var gpuImageTexelBytes: UInt64 = 0
    var gpuImageAllocatedBytes: UInt64 = 0
    var gpuImageTextureCount: UInt64 = 0
    var gpuBackgroundAllocatedBytes: UInt64 = 0
    var gpuScrollAllocatedBytes: UInt64 = 0
    var gpuScrollTextureCount: UInt64 = 0
    var gpuSubmittedResidencyBytes: UInt64 = 0
    var gpuSubmittedResidencyPeakBytes: UInt64 = 0
}

nonisolated struct TerminalImageResources: Sendable, Codable {
    var screenCount: UInt64 = 0
    var storageReservedBytes: UInt64 = 0
    var storagePixelBytes: UInt64 = 0
    var pendingReservedBytes: UInt64 = 0
    var loadingBytes: UInt64 = 0
    var loadingCapacity: UInt64 = 0
    var completionPeakBytes: UInt64 = 0
    var capturePendingReferenceBytes: UInt64 = 0
    var captureCacheReferenceBytes: UInt64 = 0
}

nonisolated extension TerminalRendererResources {
    init(storage: RenderStorageView) {
        self.init()
        gridID = storage.grid_id
        let mask = TerminalGlyphAtlas.borrow(storage.grayscale_atlas)
        let color = TerminalGlyphAtlas.borrow(storage.color_atlas)
        cpuGrayscaleBytes = UInt64(mask.pixelPlane.count)
        cpuColorBytes = UInt64(color.pixelPlane.count)
        cpuNodeBytes = UInt64(mask.nodeBytes + color.nodeBytes)
        codepointEntries = UInt64(storage.matches.used)
        codepointCapacity = UInt64(storage.matches.capacity)
        let glyphs = TerminalGlyphCache.borrow(storage.glyphs)
        glyphEntries = UInt64(glyphs.used)
        glyphCapacity = UInt64(glyphs.capacity)
        for raw in UnsafeBufferPointer(start: storage.textures, count: storage.texture_count) {
            guard let raw, let texture = Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue() as? any MTLTexture else { continue }
            let bytes = texture.pixelFormat == .r8Unorm ? 1 : 4
            gpuTexelBytes += UInt64(texture.width * texture.height * bytes)
            gpuAllocatedBytes += UInt64(texture.allocatedSize)
            gpuTextureCount += 1
        }
        gpuScrollAllocatedBytes = storage.scroll_bytes
        gpuScrollTextureCount = storage.scroll_count
    }

    mutating func add(_ images: RenderImageSlots) {
        images.forEachImage { image in
            cpuImagePendingBytes += image.pending.byteCount
            if image.texture != nil {
                gpuImageTexelBytes += UInt64(image.texel_bytes)
                gpuImageAllocatedBytes += UInt64(image.allocated_bytes)
                gpuImageTextureCount += 1
            }
        }
    }
}

nonisolated extension TerminalImageResources {
    init(channel: SessionGrid) {
        self.init()
        for storage in [channel.grid.primaryStorage, channel.grid.alternateStorage].compactMap({ $0 }) {
            let screen = storage.record.pointee.kitty_images
            screenCount += 1
            let usage = ResidentImageView(records: screen.images.records, count: screen.images.count).usage
            storageReservedBytes += screen.budget.reserved
            storagePixelBytes += usage.pixels
            pendingReservedBytes += usage.pending
            if let loading = screen.loading?.pointee.payload {
                loadingBytes += UInt64(loading.count)
                loadingCapacity += UInt64(loading.capacity)
            }
            completionPeakBytes = max(completionPeakBytes, UInt64(screen.completion_peak_bytes))
        }
        channel.images.pending?.slots.forEachImage { capturePendingReferenceBytes += $0.pending.byteCount }
        channel.images.cache.slots.forEachImage { captureCacheReferenceBytes += $0.pending.byteCount }
    }
}

private nonisolated extension RenderImageSlots {
    func forEachImage(_ body: (RenderImageRecord) -> Void) {
        for i in 0..<capacity where occupied[i] & 0x80 != 0 { body(entries[i].image) }
    }
}

private nonisolated extension RenderImagePixels {
    var byteCount: UInt64 {
        guard data != nil else { return 0 }
        let stride: UInt64
        switch pixel_format {
        case PixelLayout.gray: stride = 1
        case PixelLayout.grayAlpha: stride = 2
        case PixelLayout.rgb, PixelLayout.bgr: stride = 3
        case PixelLayout.rgba, PixelLayout.bgra: stride = 4
        default: preconditionFailure("Unknown renderer pixel format")
        }
        return UInt64(width) * UInt64(height) * stride
    }
}
