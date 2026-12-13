import GhosttyKit

private typealias CursorOwner = Unmanaged<TerminalCursorMotion>
typealias CursorMotionTarget = ghostty_cursor_motion_target_s

nonisolated func invalidateCursorMotion(_ raw: UnsafeMutableRawPointer) { CursorOwner.fromOpaque(raw).takeUnretainedValue().invalidate() }

nonisolated func cursorMotionIsActive(_ raw: UnsafeMutableRawPointer) -> Bool { CursorOwner.fromOpaque(raw).takeUnretainedValue().isActive }

nonisolated func commitCursorMotion(_ raw: UnsafeMutableRawPointer, _ token: UInt64) { CursorOwner.fromOpaque(raw).takeUnretainedValue().commit(token) }

nonisolated func presentCursorMotion(_ raw: UnsafeMutableRawPointer, _ enabled: Bool, _ input: UnsafePointer<CursorMotionTarget>?,
                                     _ presentation: Double, _ uniforms: UnsafeMutablePointer<ghostty_metal_uniforms_s>) -> UInt64 {
    let owner = CursorOwner.fromOpaque(raw).takeUnretainedValue()
    uniforms.pointee.smooth_effect = 0
    guard enabled, let glyph = input?.pointee else {
        _ = owner.sample(enabled: enabled, target: nil, presentation: presentation)
        return 0
    }
    guard let shape = TerminalCursorSolver.Shape(renderStyle: glyph.style), glyph.color.w == 255 else {
        _ = owner.sample(enabled: false, target: nil, presentation: presentation)
        return 0
    }
    let size = SIMD2(Float(glyph.width), Float(glyph.height))
    let x = Int64(glyph.grid_x) * Int64(glyph.cell_width) + Int64(glyph.padding_left) + Int64(glyph.bearing_x)
    let y = Int64(glyph.grid_y) * Int64(glyph.cell_height) + Int64(glyph.padding_top) + Int64(glyph.cell_height) - Int64(glyph.bearing_y)
    let target = TerminalCursorMotion.Target(center: .init(Float(x), Float(y)) + size * 0.5, size: size, timingWidth: Float(glyph.cell_width),
                                            shape: shape, mode: .init(rawValue: glyph.mode) ?? .responsive)
    guard let frame = owner.sample(enabled: true, target: target, presentation: presentation) else { return 0 }
    frame.write(target: target, color: glyph.color, into: &uniforms.pointee)
    return frame.token
}

nonisolated extension TerminalCursorMotion.Frame {
    @inline(__always)
    func write(target: TerminalCursorMotion.Target, color: ghostty_uchar4, into uniforms: inout ghostty_metal_uniforms_s) {
        let half = pose.size * 0.5
        let glyphHalf = target.size * 0.5
        var low = pose.center - half
        var high = pose.center + half
        let denominator = pointwiseMax(half, .init(repeating: 0.001))
        withUnsafeMutableBytes(of: &uniforms.smooth_trail) { bytes in
            let segments = bytes.bindMemory(to: ghostty_float4.self)
            pose.trail.withPoints { source in
                for index in 0..<source.count {
                    let point = source[index]
                    let offset = SIMD2(point.x, point.y)
                    let scaled = offset / denominator
                    segments[index] = .init(x: scaled.x, y: scaled.y, z: point.z, w: point.w)
                    low = pointwiseMin(low, pose.center + offset - half)
                    high = pointwiseMax(high, pose.center + offset + half)
                }
            }
        }
        if effect < 1 {
            low = pointwiseMin(low, target.center - glyphHalf)
            high = pointwiseMax(high, target.center + glyphHalf)
        }
        uniforms.smooth_center = .init(x: pose.center.x, y: pose.center.y)
        uniforms.smooth_trail_count = UInt32(pose.trail.count)
        uniforms.smooth_bounds_min = .init(x: low.x - 1, y: low.y - 1)
        uniforms.smooth_bounds_max = .init(x: high.x + 1, y: high.y + 1)
        uniforms.smooth_target = .init(x: target.center.x, y: target.center.y)
        uniforms.smooth_half_size = .init(x: half.x, y: half.y)
        uniforms.smooth_native_half_size = .init(x: glyphHalf.x, y: glyphHalf.y)
        uniforms.smooth_roundness = pose.roundness
        uniforms.smooth_color = color
        uniforms.smooth_effect = effect
        uniforms.smooth_block = pose.blockMix
    }
}

private nonisolated extension TerminalCursorSolver.Shape {
    init?(renderStyle: UInt8) {
        switch Int(renderStyle) {
        case GHOSTTY_RENDER_CURSOR_BLOCK: self = .block
        case GHOSTTY_RENDER_CURSOR_BAR: self = .bar
        case GHOSTTY_RENDER_CURSOR_UNDERLINE: self = .underline
        default: return nil
        }
    }
}
