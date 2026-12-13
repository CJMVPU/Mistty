import MisttyGPU

nonisolated extension TerminalCursorMotion {
    func present(enabled: Bool, glyph: TerminalGlyphInstance?, style: UInt8, geometry: PaneGeometry,
                 presentation: Double, uniforms: inout MisttyGPUUniforms) -> UInt64 {
        uniforms.smooth_effect = 0
        guard enabled, let glyph else {
            _ = sample(enabled: enabled, target: nil, presentation: presentation)
            return 0
        }
        guard let shape = TerminalCursorSolver.Shape(renderStyle: style), glyph.color.w == 255 else {
            _ = sample(enabled: false, target: nil, presentation: presentation)
            return 0
        }
        let cell = geometry.cell
        let size = SIMD2(Float(glyph.size.x), Float(glyph.size.y))
        let x = Int64(glyph.grid.x) * Int64(cell.width) + Int64(geometry.padding.left) + Int64(glyph.bearings.x)
        let y = Int64(glyph.grid.y) * Int64(cell.height) + Int64(geometry.padding.top) + Int64(cell.height) - Int64(glyph.bearings.y)
        let target = Target(center: .init(Float(x), Float(y)) + size * 0.5, size: size, timingWidth: Float(cell.width), shape: shape)
        guard let frame = sample(enabled: true, target: target, presentation: presentation) else { return 0 }
        let color = glyph.color
        frame.write(target: target, color: .init(x: color.x, y: color.y, z: color.z, w: color.w), into: &uniforms)
        return frame.token
    }
}

nonisolated extension TerminalCursorMotion.Frame {
    @inline(__always)
    func write(target: TerminalCursorMotion.Target, color: ShaderUchar4, into uniforms: inout MisttyGPUUniforms) {
        let half = pose.size * 0.5
        let glyphHalf = target.size * 0.5
        var low = pose.center - half
        var high = pose.center + half
        let denominator = pointwiseMax(half, .init(repeating: 0.001))
        withUnsafeMutableBytes(of: &uniforms.smooth_trail) { bytes in
            let segments = bytes.bindMemory(to: ShaderFloat4.self)
            pose.trail.withPoints { source in
                for index in 0..<source.count {
                    let point = source[index]
                    let offset = SIMD2(point.x, point.y)
                    let scaled = offset / denominator
                    segments[index] = .init(x: scaled.x, y: scaled.y, z: point.z, w: 0)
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
        case TerminalLimits.renderCursorBlock: self = .block
        case TerminalLimits.renderCursorBar: self = .bar
        case TerminalLimits.renderCursorUnderline: self = .underline
        default: return nil
        }
    }
}
