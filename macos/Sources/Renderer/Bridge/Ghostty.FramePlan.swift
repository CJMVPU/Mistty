import GhosttyKit
import Metal

typealias FrameUniforms = ghostty_metal_uniforms_s
typealias FrameImagePlacement = ghostty_metal_placement_s
typealias CellUploadInput = ghostty_metal_cells_s

extension ghostty_float2 {
    nonisolated var vector: SIMD2<Float> { .init(x, y) }
}

extension Ghostty {
    /// The synchronous call borrows prepared resources for all passes in a frame.
    nonisolated static func encodeTerminalFrame(in frame: TerminalFrameSlot, pipelines: TerminalPipelines, packet: ghostty_metal_frame_plan_s,
                                                snapshot: Bool, plane: TerminalImagePlane, wallpaper: TerminalWallpaper.Frame) -> Bool {
        guard let target: any MTLTexture = metalObject(packet.target),
              let uniforms = packet.uniforms,
              let status = packet.scene_status else { return false }
        let grayscale = frame.grayscale.texture, color = frame.color.texture
        let scenes = pipelines.scenes
        var encoded = false
        defer {
            if !encoded { scenes.reset() }
            status.pointee.allocated_bytes = scenes.allocatedBytes
            status.pointee.texture_count = scenes.textureCount
            status.pointee.active = scenes.active
        }
        let layers = pipelines.imageLayers
        let redraw = layers.textureRevision != plane.uploadRevision
        let placements = plane.items
        guard layers.update(placements: placements, revision: plane.revision, textures: plane.uploadRevision,
                            belowBackground: Int(plane.placements.below_background), belowText: Int(plane.placements.below_text), texture: { id in
            guard let image = plane.slots.entry(id)?.pointee.image, image.pending.data == nil else { return nil }
            return image.texture
        }) else { return false }
        let colorKey = uniforms.pointee.bg_color
        let key = TerminalScrollScene.Key(cells: packet.cells.background_revision, images: plane.revision,
                                          background: .init(colorKey.x, colorKey.y, colorKey.z, colorKey.w))
        var scroll = packet.scroll
        if placements.count != plane.placements.below_text { scroll.enabled = false }
        guard let scene = scenes.prepare(input: scroll, timestamp: snapshot ? nil : packet.presentation, uniforms: uniforms,
                                         key: key, redraw: redraw) else { return false }
        let region = packet.region?.pointee
        let viewport = region.map {
            MTLViewport(originX: $0.x, originY: $0.y, width: $0.width, height: $0.height, znear: 0, zfar: 1)
        }
        let clip = region.map {
            MTLScissorRect(x: Int($0.clip_x), y: Int($0.clip_y), width: Int($0.clip_width), height: Int($0.clip_height))
        }
        let buffers = frame.parameters
        let input = FrameParameterInput(uniforms: uniforms, wallpaper: wallpaper.constants, placements: placements.baseAddress,
                                        placement_count: placements.count, placement_revision: plane.revision,
                                        wallpaper_revision: wallpaper.revision)
        guard buffers.update(input, sceneDirty: scene.repaint, previous: scene.freeze == nil ? nil : scenes.presented),
              let copied = frame.cells.update(packet.cells, cell: uniforms.pointee.cell_size.vector) else { return false }
        let cursor: TerminalFramePlan.Cursor = uniforms.pointee.smooth_effect > 0 ? (uniforms.pointee.smooth_block != 0 ? .belowText : .aboveText) : .none
        let overlay = glyphOverlay(in: frame, uniforms: uniforms, cursor: cursor, stats: packet.stats)
        packet.stats?.pointee.copied = copied
        let plan = TerminalFramePlan(
            pipelines: pipelines, target: target, scene: scene.current, previous: scene.previous, freeze: scene.freeze,
            readback: metalObject(packet.readback), wallpaper: wallpaper.texture,
            uniforms: buffers.uniforms.buffer, contentUniforms: buffers.content.buffer, historyUniforms: buffers.history.buffer,
            glyphs: frame.cells.glyphs, backgrounds: frame.cells.backgrounds, wallpaperInstances: buffers.wallpaper.buffer, imageInstances: buffers.images.buffer,
            grayscale: grayscale, color: color, viewport: viewport, clip: clip,
            overlay: overlay, cursor: cursor,
            glyphCount: frame.cells.glyphCount, sceneDirty: scene.repaint, clearTarget: packet.clear_target, drawBaseColor: wallpaper.texture == nil
        )
        let images = layers.records.lazy.map { record -> TerminalFramePlan.Image? in
            guard let texture: any MTLTexture = metalObject(record.texture) else { return nil }
            return .init(texture: texture, byteOffset: UInt64(record.index * MemoryLayout<TerminalFrameParameters.ImageInstance>.stride))
        }
        frame.begin()
        encoded = plan.encode(in: frame, images: images, belowBackgroundEnd: layers.belowBackground, belowTextEnd: layers.belowText)
        guard encoded else { frame.abort(); return false }
        scenes.commit(scene, uniforms: UnsafePointer(uniforms), snapshot: snapshot)
        status.pointee.repaint = scene.repaint
        status.pointee.freeze = scene.freeze != nil
        return true
    }
}

private nonisolated func glyphOverlay(in frame: TerminalFrameSlot, uniforms: UnsafePointer<FrameUniforms>,
                                      cursor: TerminalFramePlan.Cursor, stats: UnsafeMutablePointer<ghostty_metal_overlay_stats_s>?) -> TerminalFramePlan.Overlay {
    let count = frame.cells.glyphCount
    var minShift: Float = 0
    var maxShift: Float = 0
    if uniforms.pointee.scroll_count > 0 {
        withUnsafeBytes(of: uniforms.pointee.scroll_offsets) { offsets in
            for offset in offsets.bindMemory(to: SIMD2<Float>.self).prefix(Int(uniforms.pointee.scroll_count)) {
                minShift = min(minShift, offset.x)
                maxShift = max(maxShift, offset.x)
            }
        }
    }
    let overlay = frame.cells.geometry.overlay(
        glyphCount: count, layer: cursor,
        cursor: .init(row: Int(uniforms.pointee.cursor_pos.y), screen: uniforms.pointee.screen_size.vector,
                      padding: .init(uniforms.pointee.grid_padding.w, uniforms.pointee.grid_padding.x),
                      bounds: .init(min: uniforms.pointee.smooth_bounds_min.vector, max: uniforms.pointee.smooth_bounds_max.vector),
                      minShift: minShift, maxShift: maxShift)
    )
    if let stats {
        let instances = overlay.count + (overlay.cursorSlots ? 2 : 0)
        let area = overlay.scissor.map { $0.width * $0.height } ?? (Int(uniforms.pointee.screen_size.x) * Int(uniforms.pointee.screen_size.y))
        stats.pointee = .init(instances: instances, pixels: instances == 0 ? 0 : area, glyphs: count, copied: 0)
    }
    return overlay
}
