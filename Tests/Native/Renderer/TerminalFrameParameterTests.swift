import MisttyGPU
import Metal
import Testing
@testable import Mistty

@Suite(.enabled(if: try MisttyGPUTestSupport.metal4Available(), "Requires a Metal 4 GPU"))
struct TerminalFrameParameterTests {
    @Test func placementAllocationFailureCanRetryWithoutPublishingIncompleteLayers() throws {
        var stream = RenderPlacements(), capture = RenderPlacements()
        defer { stream.release(); capture.release() }
        var draw = FrameImagePlacement()
        for index in 0..<8 {
            draw.z = Int32(index - 6)
            draw.image_id = UInt32(index)
            let appended = stream.append(draw)
            try #require(appended)
        }
        stream.finish()
        #expect(stream.below_text == 6)
        let previous = stream.items
        let failed = stream.append(draw, allocate: { _ in nil })
        #expect(!failed && stream.count == 8 && stream.items == previous)
        let rejected = capture.copy(from: stream, allocate: { _ in nil })
        #expect(!rejected && capture.count == 0)
        let copied = capture.copy(from: stream)
        try #require(copied)
        let restored = stream.append(draw)
        try #require(restored)
        stream.items[0].image_id = 200
        #expect(stream.count == 9 && capture.count == 8 && capture.items[0].image_id == 0)
        #expect(capture.below_text == 6 && capture.below_background == 0)
    }

    @Test func captureKeepsGenerationsAcrossAllocationFailureAndFiltersStaleImages() throws {
        let ids = (0..<48).map { UInt32($0) &* 2_654_435_761 }
        let placements = (Array(ids.prefix(40)) + [ids[1], ids[0]]).map { id in
            var placement = FrameImagePlacement()
            placement.image_id = id
            return placement
        }
        let bytes: [UInt8] = [51, 84, 59, 120]
        try bytes.withUnsafeBufferPointer { buffer in
            let source = RenderImagePixels(data: UnsafeMutablePointer(mutating: buffer.baseAddress), owner: nil, width: 1, height: 1,
                                           pixel_format: PixelLayout.rgba)
            for budget in 0..<64 {
                var cache = RenderImageSlots(), capture = RenderImageSlots()
                defer { cache.release(); capture.release() }
                for id in ids {
                    let prepared = cache.prepare(id, generation: UInt64(id), source: source)
                    try #require(prepared)
                }
                let unloaded = try #require(cache.entry(ids[3]))
                unloaded.pointee.image.unloading = true
                let refused = cache.prepare(ids[3], generation: 99, source: source, allocate: { _ in nil })
                #expect(!refused)
                #expect(unloaded.pointee.image.unloading && unloaded.pointee.generation == UInt64(ids[3]))
                var available = budget
                let complete = placements.withUnsafeBufferPointer {
                    TerminalImageCapture.capture($0, from: &cache, into: &capture) { count in
                        guard available > 0 else { return nil }
                        available -= 1
                        return malloc(count)
                    }
                }
                if !complete {
                    #expect(capture.count == 0 && cache.count == ids.count)
                    #expect(ids.allSatisfy { cache.entry($0)?.pointee.image.capture_selected == false })
                    try #require(placements.withUnsafeBufferPointer { TerminalImageCapture.capture($0, from: &cache, into: &capture) })
                }
                #expect(cache.count == 39 && capture.count == 39 && cache.entry(ids[3]) == nil)
                let original = try #require(capture.entry(ids[0])?.pointee.image.pending.data)
                let restored = cache.prepare(ids[0], generation: 99, source: source)
                try #require(restored)
                #expect(original != cache.entry(ids[0])?.pointee.image.pending.data && original[0] == 51)
                // Refill vacated slots, including tombstones and the image ID zero.
                for id in ids.suffix(8) {
                    let restored = cache.prepare(id, generation: 2, source: source)
                    try #require(restored)
                }
                #expect(cache.count == 47 && ids.suffix(8).allSatisfy { cache.entry($0)?.pointee.generation == 2 })
                if complete { #expect(budget >= 39); return }
            }
            Issue.record("Capture never completed within its expected allocation count")
        }
    }

    @Test func imageResourceSampleIncludesReplacementsAndDeferredUnloads() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let texture = try #require(device.makeTexture(descriptor: .texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 2, height: 2, mipmapped: false)))
        var cache = RenderImageSlots()
        defer { cache.release() }
        for index in 0..<6 {
            var entry = RenderImageEntry()
            entry.image.unloading = !index.isMultiple(of: 2)
            if index < 2 || index >= 4 {
                entry.image.pending = .init(data: malloc(16)!.assumingMemoryBound(to: UInt8.self), owner: nil, width: 2,
                                            height: 2, pixel_format: PixelLayout.rgba)
            }
            if index >= 2 {
                entry.image.texture = texture
                entry.image.texel_bytes = 24
                entry.image.allocated_bytes = 128
            }
            let inserted = cache.insert(UInt32(index), entry, allocate: { malloc($0) })
            #expect(inserted)
        }
        var sample = TerminalRendererResources()
        sample.add(cache)
        #expect(sample.cpuImagePendingBytes == 64 && sample.gpuImageTexelBytes == 96)
        #expect(sample.gpuImageAllocatedBytes == 512 && sample.gpuImageTextureCount == 4)
    }

    @Test func pixelConversionKeepsOwnershipAcrossFailedGrowthAndSharedCaptures() throws {
        let cases: [(UInt8, [UInt8], [UInt8])] = [
            (PixelLayout.gray, [71], [71, 71, 71, 255]), (PixelLayout.grayAlpha, [71, 0], [71, 71, 71, 0]),
            (PixelLayout.rgb, [52, 100, 199], [52, 100, 199, 255]), (PixelLayout.bgr, [199, 100, 52], [52, 100, 199, 255]),
            (PixelLayout.rgba, [52, 100, 199, 1], [52, 100, 199, 1]), (PixelLayout.bgra, [199, 100, 52, 1], [52, 100, 199, 1])
        ]
        for (format, source, expected) in cases {
            let raw = try #require(malloc(source.count)?.bindMemory(to: UInt8.self, capacity: source.count))
            source.withUnsafeBufferPointer { raw.initialize(from: $0.baseAddress!, count: $0.count) }
            var pixels = RenderImagePixels(data: raw, owner: nil, width: 1, height: 1, pixel_format: format)
            defer { TerminalImagePixels.release(pixels) }
            #expect(TerminalImagePixels.rgba(copying: pixels, allocate: { _ in nil }) == nil)
            if format != PixelLayout.rgba {
                #expect(!TerminalImagePixels.prepare(&pixels, allocate: { _ in nil }))
                #expect(pixels.data == raw && pixels.pixel_format == format)
            }
            let copy = try #require(TerminalImagePixels.rgba(copying: pixels))
            defer { TerminalImagePixels.release(copy) }
            #expect(copy.data != raw && Array(UnsafeBufferPointer(start: copy.data, count: 4)) == expected)
            #expect(Array(UnsafeBufferPointer(start: pixels.data, count: source.count)) == source)
            #expect(TerminalImagePixels.prepare(&pixels))
            let converted = pixels.data
            #expect(TerminalImagePixels.prepare(&pixels, allocate: { _ in nil }) && pixels.data == converted)
            #expect(!TerminalImagePixels.share(&pixels, allocate: { _ in nil }) && pixels.owner == nil)
            #expect(TerminalImagePixels.share(&pixels))
            let shared = pixels
            #expect(TerminalImagePixels.share(&pixels, allocate: { _ in nil }))
            TerminalImagePixels.release(pixels)
            TerminalImagePixels.release(shared)
            #expect(Array(UnsafeBufferPointer(start: pixels.data, count: 4)) == expected)
        }
    }

    @Test func imageLayersKeepPlacementOffsetsAndRetryAnIncompleteUpload() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 2, height: 2, mipmapped: false)
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        var permitted = false, lookups = 0
        let layers = TerminalImageLayers { permitted ? malloc($0) : nil }
        let placements = (0..<12).map { id in
            var p = FrameImagePlacement()
            p.image_id = UInt32(id)
            return p
        }
        func update(_ textures: UInt64) -> Bool {
            placements.withUnsafeBufferPointer { input in
                layers.update(placements: input, revision: 1, textures: textures, belowBackground: 3, belowText: 7) { id in
                    lookups += 1
                    return id == 1 || id == 4 ? nil : texture
                }
            }
        }
        #expect(!update(1) && layers.textureRevision == nil)
        permitted = true
        #expect(update(1))
        #expect(layers.records.map(\.index) == [0, 2, 3, 5, 6, 7, 8, 9, 10, 11])
        #expect(layers.records.allSatisfy { $0.texture === texture })
        #expect(layers.belowBackground == 2 && layers.belowText == 5)
        let cached = layers.records.baseAddress, first = lookups
        permitted = false
        #expect(update(1) && lookups == first && layers.records.baseAddress == cached)
        #expect(update(2) && lookups == first + placements.count && layers.textureRevision == 2)
    }

    @Test func cellRowsRejectOverflowAndKeepPublishedGlyphsUntilRelease() throws {
        var owner: TerminalCellRows? = TerminalCellRows()
        weak let released = owner
        do {
            let rows = try #require(owner)
            #expect(rows.resize(rows: 1, columns: 3))
            let raw = try #require(rows.append(1, row: 0))
            raw.initializeMemory(as: UInt8.self, repeating: 0, count: MemoryLayout<TerminalGlyphInstance>.stride)
            let before = rows.snapshot(revision: 1, invalidate: false)
            #expect(rows.append(Int.max, row: 0) == nil)
            #expect(!rows.resize(rows: Int.max, columns: Int.max))
            #expect(rows.begin(0))
            #expect(rows.append(Int.max, row: 0) == nil)
            rows.finish(0, commit: false)
            let after = rows.snapshot(revision: 2, invalidate: false)
            #expect(before.row_generation == after.row_generation && before.rows?.pointee.glyphs == after.rows?.pointee.glyphs)
            #expect(after.rows?.pointee.len == 1 && rows.size.cols == 3)
        }
        owner = nil
        #expect(released == nil)
    }

    @Test func nativeSceneProjectionPreservesPaddingAndTinyWindowClipping() {
        var style = RenderTextStyle()
        style.background = .init(x: 10, y: 20, z: 30, w: 64)
        style.min_contrast = 1.5
        style.linear_correction = true
        var uniforms = MisttyGPUUniforms(style: style)
        #expect(uniforms.cursor_pos.x == .max && uniforms.cursor_pos.y == .max)
        #expect(uniforms.bg_color.w == 64 && uniforms.min_contrast == 1.5 && uniforms.use_linear_correction)
        var geometry = PaneGeometry(screen: .init(width: 901, height: 611), cell: .init(width: 10, height: 20),
                                               padding: .init(top: 3, bottom: 5, right: 7, left: 4))
        uniforms.project(geometry, columns: 83, rows: 29)
        #expect(uniforms.grid_padding.x == 3 && uniforms.grid_padding.y == 67)
        #expect(uniforms.grid_padding.z == 28 && uniforms.grid_padding.w == 4)
        #expect(uniforms.projection_matrix.columns.0.x == Float(2) / 901)
        #expect(uniforms.projection_matrix.columns.1.y == Float(-2) / 611)
        #expect(uniforms.projection_matrix.columns.3.x == Float(-893) / 901)
        geometry.screen = .init(width: 1, height: 1)
        uniforms.project(geometry, columns: 1, rows: 1)
        #expect(uniforms.grid_padding.y == 7 && uniforms.grid_padding.z == 5)
        #expect(uniforms.projection_matrix.columns.0.x == Float(2) / 11)
        #expect(uniforms.projection_matrix.columns.1.y == Float(-2) / 8)
    }

    @Test func rejectedFrameCanReuseTheSameNativeCommandSlot() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let gpu = PaneGPU(device: device)
        try #require(gpu.preparePipelines(format: .bgra8Unorm))
        let pipelines = try #require(gpu.pipelines)
        let pool = try #require(gpu.makeFrames())
        defer { gpu.releaseFrames() }
        let index = try #require(pool.claim(wait: true))
        defer { pool.retire(index) }
        let frame = pool.slots[index]
        let target = try #require(device.makeTexture(descriptor: .texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 2, height: 2, mipmapped: false)))
        #expect(!TerminalRuntime.encodeTerminalFrame(in: frame, pipelines: pipelines, packet: .init(target: target, readback: nil), snapshot: true,
                                             plane: TerminalImagePlane(), wallpaper: .init()))
        let queue = try #require(device.makeMTL4CommandQueue())
        frame.begin()
        let healthy = frame.submit(to: queue, snapshot: true, acquired: { _ in }, completed: { _, _, _ in })
        #expect(healthy)
    }

    @Test func nativePaneOwnsAndRetiresItsPipelinesAndPoolsIndependently() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let gpu = PaneGPU(device: device)
        try #require(gpu.preparePipelines(format: .bgra8Unorm))
        weak let previous = gpu.pipelines
        weak let pool = gpu.makeFrames()
        #expect(pool != nil && previous != nil)
        #expect(gpu.makeFrames() == nil)
        gpu.releaseFrames()
        #expect(pool == nil && previous != nil)
        #expect(gpu.makeFrames() != nil)
        try #require(gpu.preparePipelines(format: .bgra8Unorm_srgb))
        #expect(previous == nil)
        weak let current = gpu.pipelines
        gpu.resetScene(discardPipelines: false)
        #expect(current != nil)
        gpu.resetScene(discardPipelines: true)
        #expect(current == nil)
        gpu.releaseFrames()
    }

    @Test func framePoolWaitsForTheSpecificSlotsThatRetire() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let pool = try #require(TerminalFramePool(device: device))
        let first = try #require(pool.claim(wait: true))
        let second = try #require(pool.claim(wait: true))
        let third = try #require(pool.claim(wait: true))
        #expect(Set([first, second, third]).count == 3)
        for _ in 0..<100 { #expect(pool.claim(wait: false) == nil) }
        pool.retire(second)
        #expect(pool.claim(wait: false) == second)
        #expect(pool.claim(wait: false) == nil)
        pool.retire(third)
        #expect(pool.claim(wait: true) == third)
        let draining = DispatchSemaphore(value: 0)
        let drained = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            draining.signal()
            pool.waitForRetirement()
            drained.signal()
        }
        try #require(draining.wait(timeout: .now() + 3) == .success)
        pool.retire(first)
        pool.retire(second)
        #expect(drained.wait(timeout: .now() + 0.02) == .timedOut)
        pool.retire(third)
        #expect(drained.wait(timeout: .now() + 3) == .success)
    }

    @Test func eachGPUSlotUploadsItsDirtyRegionsAndCanReplaceAGrowingOrShrinkingAtlas() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let pool = try #require(TerminalFramePool(device: device))
        for depth in [1, 4] {
            let atlas = try #require(TerminalGlyphAtlas(size: 32, depth: depth))
            let textures = pool.slots.map { depth == 1 ? $0.grayscale : $0.color }
            for slot in textures { #expect(slot.sync(atlas) == 32 * 32 * depth) }
            let marks = [UInt8](repeating: 91, count: 4 * depth)
            for (i, slot) in textures.enumerated() {
                marks.withUnsafeBytes { atlas.write(.init(x: UInt32(2 + 6 * i), y: 2, width: 2, height: 2), source: $0.baseAddress!, stride: 2 * depth) }
                #expect(slot.sync(atlas) == (i + 1) * marks.count)
                #expect(slot.sync(atlas) == 0)
            }
            for slot in textures {
                _ = try #require(slot.sync(atlas))
                var actual = [UInt8](repeating: 0, count: atlas.pixelPlane.count)
                actual.withUnsafeMutableBytes {
                    slot.texture.getBytes($0.baseAddress!, bytesPerRow: 32 * depth, from: MTLRegionMake2D(0, 0, 32, 32), mipmapLevel: 0)
                }
                #expect(actual.elementsEqual(atlas.pixelPlane))
            }
            marks.withUnsafeBytes { source in
                for _ in 0..<257 {
                    atlas.write(.init(x: 2, y: 2, width: 2, height: 2), source: source.baseAddress!, stride: 2 * depth)
                }
            }
            for slot in textures {
                let original = slot.texture
                #expect(slot.sync(atlas) == 32 * 32 * depth)
                #expect(slot.texture === original)
            }
            try #require(atlas.grow(size: 64))
            for slot in textures { #expect(slot.sync(atlas) == 64 * 64 * depth) }
            let smaller = try #require(TerminalGlyphAtlas(size: 8, depth: depth))
            for slot in textures {
                slot.version = 0
                #expect(slot.sync(smaller) == 8 * 8 * depth)
                let previous = slot.texture
                let version = slot.version
                let wrongDepth = try #require(TerminalGlyphAtlas(size: 4, depth: depth == 4 ? 1 : 4))
                #expect(slot.sync(wrongDepth) == nil)
                #expect(slot.texture === previous && slot.version == version)
            }
        }
    }

    @Test func failedAtlasGrowthPreservesOwnedPixelsAndThePublishedGeneration() throws {
        #expect(TerminalGlyphAtlas.byteCount(size: 32_768, depth: 4) == 4_294_967_296)
        #expect(TerminalGlyphAtlas(size: .max, depth: 4) == nil)
        #expect(TerminalGlyphAtlas(size: 16, depth: 2) == nil)
        let atlas = try #require(TerminalGlyphAtlas(size: 8, depth: 3))
        let pixels: [UInt8] = [17, 31, 47]
        let region = AtlasRegion(x: 2, y: 3, width: 1, height: 1)
        pixels.withUnsafeBytes { atlas.write(region, source: $0.baseAddress!, stride: 3) }
        let address = atlas.pixelPlane.baseAddress
        let snapshot = Array(atlas.pixelPlane)
        let version = atlas.version
        // The byte count fits Int, but this allocation exceeds the Darwin process address space.
        #expect(!atlas.grow(size: 1 << 30))
        #expect(!atlas.grow(size: .max))
        #expect(!atlas.grow(size: 4))
        #expect(atlas.grow(size: 8))
        #expect(atlas.version == version && atlas.pixelPlane.baseAddress == address)
        #expect(Array(atlas.pixelPlane) == snapshot)
        try #require(atlas.grow(size: 16))
        #expect(atlas.version > version && atlas.pixelPlane.baseAddress != address)
        let start = (3 * 16 + 2) * 3
        #expect(Array(atlas.pixelPlane[start..<(start + 3)]) == pixels)
        withUnsafeTemporaryAllocation(of: AtlasRegion.self, capacity: 8) { changes in
            #expect(atlas.changes(since: version, into: changes) == 1)
            #expect(changes[0].width == 16 && changes[0].height == 16)
        }
    }

    @Test func slotsPreserveConstantsAndPlacementOrderAcrossRetries() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let slots = try (0..<3).map { _ in try #require(TerminalFrameParameters(device: device)) }
        var current = FrameUniforms()
        current.target_origin = .init(x: 13, y: 24)
        current.scroll_mode = 2
        current.scroll_count = 3
        var previous = current
        previous.target_origin = .init(x: 44, y: 55)
        previous.scroll_count = 1
        var wall = FrameWallpaper(opacity: 0.25, info: 67)
        var placements = [
            FrameImagePlacement(image_id: 1, x: -2, y: 3, z: 10, width: 8, height: 9,
                                cell_offset_x: 1, cell_offset_y: 2, source_x: 3, source_y: 4, source_width: 5, source_height: 6),
            FrameImagePlacement(image_id: 1, x: 11, y: 13, z: 20, width: 17, height: 19,
                                cell_offset_x: 2, cell_offset_y: 3, source_x: 5, source_y: 7, source_width: 11, source_height: 13)
        ]
        var revision: UInt64 = 1
        func update(_ slot: TerminalFrameParameters, count: Int? = nil, sceneDirty: Bool = true) -> Bool {
            withUnsafePointer(to: &current) { uniforms in
                withUnsafePointer(to: &previous) { history in
                    placements.withUnsafeBufferPointer { images in
                        slot.update(.init(uniforms: UnsafeMutablePointer(mutating: uniforms), wallpaper: wall, placements: images.baseAddress,
                                          placement_count: count ?? images.count, placement_revision: revision, wallpaper_revision: revision),
                                    sceneDirty: sceneDirty, previous: history.pointee)
                    }
                }
            }
        }
        func floats(_ slot: TerminalFrameParameters) -> [Float] {
            Array(UnsafeBufferPointer(start: slot.images.address.assumingMemoryBound(to: Float.self), count: 20))
        }
        let original: [Float] = [-2, 3, 1, 2, 3, 4, 5, 6, 8, 9, 11, 13, 2, 3, 5, 7, 11, 13, 17, 19]
        #expect(MemoryLayout<TerminalFrameParameters.ImageInstance>.stride == 40)
        for slot in slots {
            try #require(update(slot))
            #expect(floats(slot) == original)
            let final = slot.uniforms.address.assumingMemoryBound(to: FrameUniforms.self).pointee
            let content = slot.content.address.assumingMemoryBound(to: FrameUniforms.self).pointee
            let history = slot.history.address.assumingMemoryBound(to: FrameUniforms.self).pointee
            #expect(final.target_origin.vector == SIMD2(13, 24) && final.scroll_count == 3 && final.scroll_mode == 2)
            #expect(content.target_origin.vector == .zero && content.scroll_count == 0 && content.scroll_mode == 1)
            #expect(history.target_origin.vector == .zero && history.scroll_count == 1 && history.scroll_mode == 2)
        }
        current.screen_size = .init(x: 200, y: 90)
        placements[0].x = 77
        wall.opacity = 0.5
        for i in 0..<30 {
            let slot = slots[i % 3]
            try #require(update(slot, sceneDirty: false))
            #expect(floats(slot) == original)
            #expect(slot.uniforms.address.load(as: FrameUniforms.self).screen_size.x == 200)
            #expect(slot.content.address.load(as: FrameUniforms.self).screen_size.x == 0)
            #expect(slot.wallpaper.address.load(as: Float.self) == 0.25)
        }
        revision += 1
        #expect(!update(slots[0], count: .max))
        for slot in slots {
            #expect(floats(slot)[0] == -2)
            try #require(update(slot))
            #expect(floats(slot)[0] == 77)
            #expect(slot.wallpaper.address.load(as: Float.self) == 0.5)
        }
    }
}
