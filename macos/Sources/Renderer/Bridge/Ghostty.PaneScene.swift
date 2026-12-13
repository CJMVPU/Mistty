import Foundation
import GhosttyKit
import Metal
import Synchronization

/// The worker and compositor coordinate through PaneUpdateCycle. Snapshot
/// and memory sampling can also enter the draw lock independently.
nonisolated final class TerminalPaneScene: @unchecked Sendable {
    let lock = NSLock()
    let gpu: PaneGPU
    weak var presentation: TerminalPresentation?
    let trace: TerminalFrameTrace?
    let uniforms = UnsafeMutablePointer<ghostty_metal_uniforms_s>.allocate(capacity: 1)
    let rows = TerminalCellRows()
    let cursor = TerminalCursorMotion()
    let failed = Atomic(false)
    let healthy = Atomic(true)
    var grid: UnsafeMutablePointer<RenderFontGrid>
    var style: PaneStyleUpdate
    var geometry: ghostty_pane_geometry_s
    var visible = true
    var focused = true
    var generation: UInt64 = 0
    var sequence: UInt64 = 0
    var submissions: UInt64 = 0
    var rebuilt = true
    var status = ghostty_metal_scene_status_s()
    var revision: UInt64 = 0
    var invalidate = Set<Int>()
    var displayed: TerminalViewportFrame?
    var scrollbarDirty = false
    private var annotations: TerminalFrameAnnotations?
    private var pattern: PointerPattern?

    var width: UInt32 { geometry.screen.width }
    var height: UInt32 { geometry.screen.height }
    var pixelFormat: MTLPixelFormat { style.compiled.linear_blending ? .bgra8Unorm_srgb : .bgra8Unorm }
    var format: UInt32 { UInt32(pixelFormat.rawValue) }

    init(gpu: PaneGPU, presentation: TerminalPresentation, trace: TerminalFrameTrace?, style: PaneStyleUpdate,
         grid: UnsafeMutableRawPointer, geometry: ghostty_pane_geometry_s) {
        self.gpu = gpu
        self.presentation = presentation
        self.trace = trace
        self.style = style
        self.grid = grid.assumingMemoryBound(to: RenderFontGrid.self)
        self.geometry = geometry
        uniforms.initialize(to: .init(style: style.compiled))
        rows.configure(grid: grid, features: style.features)
        project()
    }

    deinit {
        uniforms.deinitialize(count: 1)
        uniforms.deallocate()
    }

    func resetScroll() {
        presentation?.scrollHit.withLock { $0 = .init() }
        if status.texture_count > 0 { gpu.resetScene(discardPipelines: false) }
        status = .init()
    }

    func shutdown() {
        gpu.releaseFrames()
        resetScroll()
        gpu.resetScene(discardPipelines: true)
    }

    private func project() {
        let metrics = grid.pointee.metrics
        uniforms.pointee.cell_size = .init(x: Float(metrics.cell_width), y: Float(metrics.cell_height))
        var layout = geometry
        layout.cell = .init(width: metrics.cell_width, height: metrics.cell_height)
        let size = uniforms.pointee.grid_size
        uniforms.pointee.project(layout, columns: size.x, rows: size.y)
        presentation?.configure(.init(width: width, height: height, format: format, latency: style.compiled.frame_latency, tracing: trace != nil))
    }

    func configure(_ settings: ghostty_render_scene_settings_s, style next: PaneStyleUpdate?) {
        lock.lock()
        defer { lock.unlock() }
        if focused != settings.focused || visible != settings.visible {
            cursor.invalidate()
            focused = settings.focused
            visible = settings.visible
            trace?.emit("state", focused ? 1 : 0, visible ? 1 : 0, 0)
            if !visible { shutdown() }
        }
        if grid != settings.grid.assumingMemoryBound(to: RenderFontGrid.self) {
            grid = settings.grid.assumingMemoryBound(to: RenderFontGrid.self)
            if let frames = gpu.frames {
                for slot in frames.slots {
                    slot.grayscale.version = 0
                    slot.color.version = 0
                }
            }
            annotations = nil
        }
        let size = settings.geometry
        if width != size.screen.width || height != size.screen.height ||
            geometry.cell.width != size.cell.width || geometry.cell.height != size.cell.height ||
            geometry.padding.top != size.padding.top || geometry.padding.bottom != size.padding.bottom ||
            geometry.padding.left != size.padding.left || geometry.padding.right != size.padding.right {
            resetScroll()
            invalidate = [0, 1, 2]
            geometry = size
        }
        if let next {
            resetScroll()
            let new = next.compiled
            if style.compiled.linear_blending != new.linear_blending || style.compiled.linear_correction != new.linear_correction {
                gpu.resetScene(discardPipelines: true)
                invalidate = [0, 1, 2]
            }
            style = next
            annotations = nil
            uniforms.pointee.min_contrast = new.min_contrast
            uniforms.pointee.use_display_p3 = new.display_p3
            uniforms.pointee.use_linear_blending = new.linear_blending
            uniforms.pointee.use_linear_correction = new.linear_correction
            gpu.channel?.images.wallpaper.configure(next.wallpaper)
            rows.configure(grid: grid, features: next.features)
        }
        project()
    }

    func prepare(channel: SessionGrid, frame: inout PaneFrameState, highlights: PaneHighlights) {
        let start = trace == nil ? 0 : clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        var preedit: TerminalPreedit?
        var mouse = FramePointer()
        let snapshot = channel.read(demand: true) { () -> TerminalViewportFrame? in
            if let trace { trace.emit("terminal_lock", clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start, 0, 0) }
            let input = channel.address.pointee.input
            mouse = input.pointer.pointee
            if let owner = input.preedit.pointee { preedit = Unmanaged<TerminalPreedit>.fromOpaque(owner).takeUnretainedValue() }
            if !channel.grid.modes.pointee.enabled(.synchronizedOutput) { frame.output_revision = channel.revision.pointee }
            return lock.withLock {
                channel.text.take(channel, scroll: style.compiled.scroll_output, now: frame.now_ns, playback: &frame.playback)
            }
        }
        guard let snapshot else { return }
        if mouse.present && mouse.mods == 8 && pattern == nil { pattern = PointerPattern() }
        let next = TerminalFrameAnnotations(snapshot, search: highlights, mouse: mouse, pattern: style.compiled.link_url ? pattern : nil)
        lock.lock()
        defer { lock.unlock() }
        defer { withExtendedLifetime(preedit) {} }
        revision &+= 1
        if revision == 0 {
            rows.invalidate()
            invalidate = [0, 1, 2]
        }
        var batch = style.compiled.defaults
        batch.preedit = preedit.map { Unmanaged.passUnretained($0).toOpaque() }
        batch.trace = trace.map { Unmanaged.passUnretained($0).toOpaque() }
        batch.grid = UnsafePointer(grid)
        batch.uniforms = uniforms
        batch.rows = snapshot.identity.rows
        batch.columns = snapshot.identity.columns
        batch.cursor_x = snapshot.cursorX
        batch.cursor_y = snapshot.cursorY
        batch.full = frame.pending
        batch.paint.visible_columns = UInt32(batch.columns)
        batch.paint.defaults = .init(foreground: snapshot.foreground, background: snapshot.background)
        batch.visibility = .init(style: snapshot.cursorStyle, in_viewport: snapshot.cursorY != .max, preedit: preedit != nil,
                                 password: snapshot.password, visible: snapshot.visible, focused: focused, blinking: snapshot.blinking,
                                 blink_phase: frame.cursor_visible)
        batch.cursor.override_color = snapshot.cursorColor == .max ? UInt32(GHOSTTY_ROW_DEFAULT) : snapshot.cursorColor
        batch.cursor.focused = focused
        batch.cursor.viewport_tail = snapshot.wideTail
        batch.cursor_word = snapshot.cursorWord
        let result = withUnsafeMutablePointer(to: &frame.blink_needed) { blink in
            batch.blink_needed = blink
            return next.rebuild(snapshot, previous: displayed, last: annotations, cells: rows, batch: batch)
        }
        frame.pending = result <= 0
        guard result >= 0 else { return }
        rebuilt = true
        if displayed?.offset != snapshot.offset || displayed?.total != snapshot.total || displayed?.identity.rows != batch.rows {
            scrollbarDirty = true
        }
        displayed = snapshot
        annotations = next
        let background = snapshot.background
        uniforms.pointee.bg_color = .init(x: UInt8(truncatingIfNeeded: background), y: UInt8(truncatingIfNeeded: background >> 8),
                                          z: UInt8(truncatingIfNeeded: background >> 16), w: style.compiled.glass ? 0 : style.compiled.background.w)
    }

    func resources() -> TerminalRendererResources {
        let font = grid.pointee
        let mutex = font.lock.assumingMemoryBound(to: pthread_rwlock_t.self)
        precondition(pthread_rwlock_rdlock(mutex) == 0)
        defer { precondition(pthread_rwlock_unlock(mutex) == 0) }
        var textures: [UnsafeRawPointer?] = []
        if let frames = gpu.frames {
            for slot in frames.slots {
                for texture in [slot.grayscale.texture, slot.color.texture] {
                    textures.append(UnsafeRawPointer(Unmanaged.passUnretained(texture as AnyObject).toOpaque()))
                }
            }
        }
        var sample = textures.withUnsafeBufferPointer { buffer in
            TerminalRendererResources(storage: .init(grid_id: font.resource_id, scroll_bytes: UInt64(status.allocated_bytes),
                scroll_count: UInt64(status.texture_count), grayscale_atlas: UnsafeRawPointer(font.atlas_grayscale),
                color_atlas: UnsafeRawPointer(font.atlas_color), matches: font.codepoints.pointee,
                glyphs: UnsafeRawPointer(font.glyphs), textures: buffer.baseAddress, texture_count: buffer.count))
        }
        if let images = gpu.channel?.images {
            sample.add(images.live.slots)
            images.wallpaper.sample(&sample)
        }
        return sample
    }
}
