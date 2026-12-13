import AppKit
import GhosttyKit
import Metal

nonisolated extension TerminalPaneScene {
    private func publishScrollbar() {
        guard scrollbarDirty, let frame = displayed else { return }
        scrollbarDirty = false
        presentation?.publishScrollbar(total: frame.total, offset: frame.offset, length: UInt64(frame.identity.rows))
    }

    private func publishHit() {
        guard let frame = displayed else { return }
        var hit = ScrollHitFrame()
        withUnsafeMutableBytes(of: &hit.rects) { output in
            withUnsafeBytes(of: uniforms.pointee.scroll_rects) { output.copyMemory(from: $0) }
        }
        withUnsafeMutableBytes(of: &hit.offsets) { output in
            withUnsafeBytes(of: uniforms.pointee.scroll_offsets) { output.copyMemory(from: $0) }
        }
        hit.count = uniforms.pointee.scroll_count
        hit.viewport = Int(frame.offset)
        hit.alternate = frame.identity.alternate
        hit.epoch = frame.journal.epoch
        hit.serial = frame.journal.serial
        hit.width = width
        hit.height = height
        presentation?.publishHit(hit)
    }

    private func sampleCursor(motion: Bool, time: Double) -> UInt64 {
        let enabled = motion && style.compiled.cursor_effect && focused && visible
        let owner = Unmanaged.passUnretained(cursor).toOpaque()
        var shape = RenderCursorStyle.hidden
        guard enabled, let raw = rows.cursor(&shape) else {
            return presentCursorMotion(owner, enabled, nil, time, uniforms)
        }
        let glyph = raw.assumingMemoryBound(to: TerminalGlyphInstance.self).pointee
        let color = glyph.color
        var input = CursorMotionTarget(cell_width: geometry.cell.width, cell_height: geometry.cell.height,
            padding_left: geometry.padding.left, padding_top: geometry.padding.top,
            width: glyph.size.x, height: glyph.size.y, grid_x: glyph.grid.x, grid_y: glyph.grid.y,
            bearing_x: glyph.bearings.x, bearing_y: glyph.bearings.y,
            color: .init(x: color.x, y: color.y, z: color.z, w: color.w), style: shape, mode: style.compiled.effect_mode)
        return presentCursorMotion(owner, enabled, &input, time, uniforms)
    }

    private func sync(_ slot: TerminalFrameSlot) -> Bool {
        let font = grid.pointee
        let mask = TerminalGlyphAtlas.borrow(font.atlas_grayscale)
        let color = TerminalGlyphAtlas.borrow(font.atlas_color)
        guard mask.version != slot.grayscale.version || color.version != slot.color.version else { return true }
        let mutex = font.lock.assumingMemoryBound(to: pthread_rwlock_t.self)
        precondition(pthread_rwlock_rdlock(mutex) == 0)
        defer { precondition(pthread_rwlock_unlock(mutex) == 0) }
        for (index, atlas) in [mask, color].enumerated() {
            let texture = index == 0 ? slot.grayscale : slot.color
            guard atlas.version != texture.version else { continue }
            let start = trace == nil ? 0 : clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            let previous = texture.texture.width
            guard let bytes = texture.sync(atlas) else { return false }
            trace?.emit("atlas_upload", clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start, UInt64(bytes), UInt64(index))
            if texture.texture.width != previous {
                trace?.emit("atlas_resize", UInt64(previous), UInt64(texture.texture.width), UInt64(index))
            }
        }
        return true
    }

    private struct Output {
        let region: UnsafePointer<PaneRegion>?
        let texture: any MTLTexture
        let scaled: (any MTLTexture)?
        let snapshot: Bool
        let time: Double
    }

    private func encodePlan(slot: TerminalFrameSlot, index: Int, output: Output, motion: Bool,
                            stats: UnsafeMutablePointer<ghostty_metal_overlay_stats_s>?) -> Bool {
        let region = output.region, texture = output.texture, scaled = output.scaled
        let snapshot = output.snapshot, time = output.time
        guard let pipelines = gpu.pipelines, let images = gpu.channel?.images,
              let wallpaper = images.wallpaper.prepare(device: gpu.device) else { return false }
        images.live.upload(device: Unmanaged.passUnretained(gpu.device as AnyObject).toOpaque(), resources: Ghostty.resourceAPI)
        let journal = displayed?.journal ?? .init()
        let now = Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9
        let cells = rows.snapshot(revision: revision, invalidate: invalidate.contains(index))
        let target = Unmanaged.passUnretained(texture as AnyObject).toOpaque()
        let readback = scaled.map { Unmanaged.passUnretained($0 as AnyObject).toOpaque() }
        defer { withExtendedLifetime((texture, scaled)) {} }
        return withUnsafeBytes(of: journal.events) { bytes in
            let events = bytes.bindMemory(to: ghostty_scroll_event_s.self)
            let scroll = ScrollInput(events: events.baseAddress, capacity: events.count, serial: journal.serial, epoch: journal.epoch,
                viewport_serial: journal.viewport_serial, viewport: Int(displayed?.offset ?? 0), now: now, fraction: journal.viewport_fraction,
                cell_height: Float(geometry.cell.height), rows: displayed?.identity.rows ?? 0, cols: displayed?.identity.columns ?? 0,
                alternate: displayed?.identity.alternate ?? false, enabled: motion && style.compiled.smooth_scroll,
                animate: journal.viewport_animate, precision: journal.viewport_precision)
            return withUnsafeMutablePointer(to: &status) { scene in
                let packet = ghostty_metal_frame_plan_s(target: target, readback: readback, uniforms: uniforms, region: region,
                    cells: cells, stats: stats, scroll: scroll, presentation: region == nil ? now : time,
                    scene_status: scene, clear_target: snapshot && region == nil)
                return Ghostty.encodeTerminalFrame(in: slot, pipelines: pipelines, packet: packet, snapshot: snapshot,
                                                   plane: images.live, wallpaper: wallpaper)
            }
        }
    }

    /// Called under the draw lock. GPU feedback touches only atomic state and
    /// the pool condition, so a synchronous snapshot can safely wait here.
    func encode(texture: any MTLTexture, queue: any MTL4CommandQueue, scaled: (any MTLTexture)?,
                region: UnsafePointer<PaneRegion>?, time: Double, snapshot: Bool) -> (status: UInt8, animated: Bool) {
        defer { publishScrollbar() }
        let failure = (PaneEncoding.failed, false)
        guard visible && width != 0 && height != 0, let presentation else { return failure }
        var success = false
        defer {
            if !success && region != nil {
                failed.store(true, ordering: .releasing)
                rebuilt = true
                cursor.invalidate()
            }
        }
        let start = trace == nil ? 0 : clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let cold = gpu.frames == nil
        guard let pool = gpu.frames ?? gpu.makeFrames() else { return failure }
        if cold {
            invalidate = Set(pool.slots.indices)
            trace?.emit("rebuild", clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start, 0, 0)
        }
        let waiting = trace == nil ? 0 : clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        guard let index = pool.claim(wait: snapshot || region == nil) else { return (PaneEncoding.busy, false) }
        trace?.emit("frame_slot", clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - waiting, 0, 0)
        var submitted = false
        defer { if !submitted || snapshot { pool.retire(index) } }
        let slot = pool.slots[index]
        guard gpu.pipelines != nil || gpu.preparePipelines(format: pixelFormat) else { return failure }
        let motion = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let token = snapshot ? 0 : sampleCursor(motion: motion, time: time)
        if failed.exchange(false, ordering: .acquiringAndReleasing) { resetScroll() }
        uniforms.pointee.scroll_mode = 2
        uniforms.pointee.target_origin = .init(x: Float(region?.pointee.x ?? 0), y: Float(region?.pointee.y ?? 0))
        guard sync(slot) else { return failure }
        var stats = ghostty_metal_overlay_stats_s()
        let encoded = withUnsafeMutablePointer(to: &stats) { stats in
            let output = Output(region: region, texture: texture, scaled: scaled, snapshot: snapshot, time: time)
            return encodePlan(slot: slot, index: index, output: output, motion: motion, stats: trace == nil ? nil : stats)
        }
        guard encoded else {
            failed.store(true, ordering: .releasing)
            return failure
        }
        if !snapshot { sequence &+= 1 }
        submitted = true
        let accepted = slot.submit(to: queue, snapshot: snapshot, acquired: { presentation.submitted(bytes: $0) },
                                   completed: { [self] bytes, ok, seconds in
            if let trace, seconds.isFinite && seconds > 0 {
                trace.emit(snapshot ? "snapshot_gpu" : "gpu", UInt64(seconds * 1e9), ok ? 1 : 0, 0)
            }
            if !snapshot {
                if !ok {
                    cursor.invalidate()
                    failed.store(true, ordering: .releasing)
                }
                if healthy.exchange(ok, ordering: .acquiringAndReleasing) != ok {
                    presentation.publishHealth(ok)
                }
                pool.retire(index)
            }
            presentation.completed(bytes: bytes, healthy: ok, snapshot: snapshot)
        })
        invalidate.remove(index)
        if status.repaint {
            submissions &+= 1
            trace?.emit("content_draw", 1, 0, 0)
        }
        if status.freeze { trace?.emit("scroll_freeze", 1, 0, 0) }
        if let trace {
            trace.emit("overlay", UInt64(stats.glyphs), UInt64(stats.instances), UInt64(stats.pixels))
            if uniforms.pointee.scroll_count > 0 {
                let offset = uniforms.pointee.scroll_offsets.0
                trace.emit("scroll", UInt64(uniforms.pointee.scroll_count), UInt64(abs(offset.x) * 1000), UInt64(abs(offset.y) * 1000))
            }
            trace.emit(snapshot ? "snapshot" : "draw", clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start,
                       UInt64(stats.copied), snapshot ? 0 : UInt64(uniforms.pointee.smooth_trail_count))
        }
        guard accepted else {
            failed.store(true, ordering: .releasing)
            return failure
        }
        if !snapshot {
            rebuilt = false
            if token != 0 { cursor.commit(token) }
            publishHit()
        }
        success = true
        return (PaneEncoding.prepared, cursor.isActive || status.active)
    }
}
