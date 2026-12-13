import GhosttyKit
import Metal
import Testing
@testable import Ghostty

@Suite(.enabled(if: try MetalTestSupport.metal4Available(), "Requires a Metal 4 GPU"))
struct TerminalScrollSceneTests {
    @Test func interruptedScrollShowsPixelsFromTheLastComposedScene() throws {
        let targets = try #require(TerminalSnapshotRenderer().prepare(width: 8, height: 8, format: .bgra8Unorm, limit: 0))
        let device = targets.queue.device
        let pipelines = try TerminalPipelines(device: device, format: .bgra8Unorm)
        let slot = try #require(TerminalFrameSlot(device: device))
        var u = FrameUniforms()
        u.screen_size = .init(x: 8, y: 8)
        u.grid_size = .init(x: 4, y: 4)
        u.cell_size = .init(x: 2, y: 2)
        u.scroll_mode = 2
        u.use_display_p3 = true
        var event = ScrollEvent(rect: .init(left: 0, top: 0, right: 4, bottom: 4), rows: -1)
        var packet = ghostty_metal_frame_plan_s()
        packet.target = Unmanaged.passUnretained(targets.target as AnyObject).toOpaque()
        packet.clear_target = true
        let rows = [ghostty_metal_glyph_row_s](repeating: .init(), count: 4)
        let versions = [UInt64](repeating: 1, count: 4)
        let transparent = [UInt32](repeating: 0, count: 16)
        var status = ghostty_metal_scene_status_s()
        func frame(_ rgb: SIMD3<UInt8>, serial: UInt64, time: Double) throws -> [UInt32] {
            u.bg_color = .init(x: rgb.x, y: rgb.y, z: rgb.z, w: 255)
            packet.presentation = time
            let encoded = withUnsafeMutablePointer(to: &u) { uniforms in
                withUnsafePointer(to: &event) { events in
                    withUnsafeMutablePointer(to: &status) { output in
                        rows.withUnsafeBufferPointer { glyphs in
                            versions.withUnsafeBufferPointer { versions in
                                transparent.withUnsafeBytes { backgrounds in
                                    packet.cells = .init(rows: glyphs.baseAddress, versions: versions.baseAddress, backgrounds: backgrounds.baseAddress,
                                                         cursor_before: nil, cursor_after: nil, row_count: 4, columns: 4, glyph_count: 2,
                                                         revision: 1, row_generation: 1, background_revision: 1, invalidate: false)
                                    packet.uniforms = uniforms
                                    packet.scene_status = output
                                    packet.scroll = .init(events: events, capacity: 1, serial: serial, epoch: 1, viewport_serial: 0, viewport: 0,
                                                          now: time, fraction: 0, cell_height: 2, rows: 4, cols: 4, alternate: true,
                                                          enabled: true, animate: true, precision: false)
                                    return Ghostty.encodeTerminalFrame(in: slot, pipelines: pipelines, packet: packet, snapshot: false, plane: TerminalImagePlane(), wallpaper: .init())
                                }
                            }
                        }
                    }
                }
            }
            try #require(encoded)
            let healthy = slot.submit(to: targets.queue, snapshot: true, acquired: { _ in }, completed: { _, _, _ in })
            try #require(healthy)
            var pixels = [UInt32](repeating: 0, count: 64)
            pixels.withUnsafeMutableBytes {
                targets.target.getBytes($0.baseAddress!, bytesPerRow: 32, from: MTLRegionMake2D(0, 0, 8, 8), mipmapLevel: 0)
            }
            return pixels
        }
        let red: UInt32 = 0xFFFF0000, green: UInt32 = 0xFF00FF00, blue: UInt32 = 0xFF0000FF
        #expect(try frame(.init(255, 0, 0), serial: 0, time: 1) == Array(repeating: red, count: 64))
        _ = try frame(.init(0, 255, 0), serial: 1, time: 2)
        let halfway = try frame(.init(0, 255, 0), serial: 1, time: 2.05)
        #expect(halfway == Array(repeating: red, count: 8) + Array(repeating: green, count: 56))
        let interrupted = try frame(.init(0, 0, 255), serial: 2, time: 2.05)
        #expect(status.freeze)
        #expect(interrupted == Array(repeating: red, count: 8) + Array(repeating: green, count: 16) + Array(repeating: blue, count: 40))
    }

    @Test func paneReusesContentAndFreezesOnlyInterruptedScroll() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let cache = TerminalScrollScene(device: device, format: .bgra8Unorm_srgb)
        var uniforms = FrameUniforms()
        uniforms.screen_size = .init(x: 96, y: 64)
        uniforms.cell_size = .init(x: 8, y: 8)
        let rect = ScrollRect(left: 0, top: 0, right: 12, bottom: 8)
        var event = ScrollEvent(rect: rect, rows: -1)
        var serial: UInt64 = 0
        var revision: UInt64 = 1
        func draw(_ time: Double?, redraw: Bool = false) throws -> TerminalScrollScene.Plan {
            try withUnsafePointer(to: &event) { events in
                let input = ScrollInput(events: events, capacity: 1, serial: serial, epoch: 1, viewport_serial: 0, viewport: 0,
                                        now: time ?? 9, fraction: 0, cell_height: 8, rows: 8, cols: 12, alternate: true,
                                        enabled: true, animate: true, precision: false)
                let value = cache.prepare(input: input, timestamp: time, uniforms: &uniforms,
                                          key: .init(cells: revision, images: 1, background: .init(0, 0, 0, 255)), redraw: redraw)
                let plan = try #require(value)
                cache.commit(plan, uniforms: &uniforms, snapshot: time == nil)
                return plan
            }
        }

        let initial = try draw(1)
        #expect(initial.repaint && initial.freeze == nil && initial.current === initial.previous)
        #expect(initial.current.pixelFormat == .bgra8Unorm_srgb)
        for _ in 0..<100 {
            let cached = try draw(1)
            #expect(!cached.repaint && cached.freeze == nil && cached.current === initial.current)
        }
        serial += 1
        revision += 1
        let first = try draw(1.01)
        #expect(first.repaint && first.freeze == nil && first.previous === initial.current && first.current !== first.previous)
        #expect(cache.textureCount == 2)
        _ = try draw(1.04)
        let shown = uniforms.scroll_offsets.0.x
        #expect(shown > 0 && shown < 8)
        _ = try draw(nil)
        #expect(uniforms.scroll_offsets.0.x == shown && cache.presented?.scroll_offsets.0.x == shown)
        event.rows = 1
        serial += 1
        revision += 1
        let reverse = try draw(1.045)
        let freeze = try #require(reverse.freeze)
        #expect(freeze.scene === first.current && freeze.previous === first.previous)
        #expect(freeze.target !== first.current && freeze.target !== first.previous && reverse.previous === freeze.target)
        #expect(cache.textureCount == 3 && cache.allocatedBytes > 0)
        let settled = try draw(2)
        #expect(!settled.repaint && settled.freeze == nil && settled.current === settled.previous)
        #expect(!cache.active && uniforms.scroll_count == 0)
        let forced = try draw(2, redraw: true)
        #expect(forced.repaint)
        uniforms.screen_size.x = 100
        let resized = try draw(3)
        #expect(resized.repaint && resized.current.width == 100 && cache.textureCount == 1)
        uniforms.screen_size.x = 100_000
        let oversized = cache.prepare(input: .init(), timestamp: nil, uniforms: &uniforms,
                                      key: .init(cells: revision, images: 1, background: .zero), redraw: true)
        #expect(oversized == nil && cache.textureCount == 0)
        uniforms.screen_size.x = 96
        let recovered = try draw(4)
        #expect(recovered.repaint && recovered.current.width == 96)
        cache.reset()
        cache.reset()
        #expect(cache.allocatedBytes == 0 && cache.textureCount == 0 && cache.presented == nil)
    }
}
