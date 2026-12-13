import Metal

/// A pane shares these scene textures across its in-flight frame slots. The draw
/// lock serializes callers and the Metal queue orders writes after prior reads.
nonisolated final class TerminalScrollScene {
    struct Key: Equatable {
        let cells, images: UInt64
        let background: SIMD4<UInt8>
    }

    struct Plan {
        let current, previous: any MTLTexture
        let freeze: TerminalFramePlan.Freeze?
        let repaint: Bool
        fileprivate let scene, history: Int?
        fileprivate let key: Key
    }

    private let device: any MTLDevice
    private let format: TerminalGPUResources.TextureKind
    private var textures = InlineArray<3, (any MTLTexture)?>(repeating: nil)
    private var size = SIMD2<Int>.zero
    private var scene, history: Int?
    private var key: Key?
    private var motion = ScrollMotionState()
    private(set) var presented: FrameUniforms?
    private(set) var allocatedBytes = 0, textureCount = 0
    var active: Bool { motion.animating }

    init(device: any MTLDevice, format: MTLPixelFormat) {
        self.device = device
        self.format = format == .bgra8Unorm_srgb ? .linearContent : .content
    }

    func reset() {
        textures = .init(repeating: nil)
        size = .zero
        scene = nil
        history = nil
        key = nil
        presented = nil
        allocatedBytes = 0
        textureCount = 0
        motion = .init()
    }

    private func acquire(excluding first: Int?, _ second: Int? = nil) -> Int? {
        for index in textures.indices where index != first && index != second {
            if textures[index] == nil {
                guard let texture = TerminalGPUResources.makeTexture(device: device, kind: format, width: size.x, height: size.y,
                                                                     pixels: .init(start: nil, count: 0)) else { return nil }
                textures[index] = texture
                allocatedBytes += texture.allocatedSize
                textureCount += 1
            }
            return index
        }
        return nil
    }

    func prepare(input: ScrollInput, timestamp: Double?, uniforms: UnsafeMutablePointer<FrameUniforms>, key next: Key, redraw: Bool) -> Plan? {
        let screen = SIMD2<Int>(Int(uniforms.pointee.screen_size.x), Int(uniforms.pointee.screen_size.y))
        if size != screen { reset(); size = screen }
        var previous = history
        var freeze: TerminalFramePlan.Freeze?
        if timestamp != nil, motion.update(input), let scene {
            if let history, let presented, presented.scroll_count > 0 {
                guard let index = acquire(excluding: scene, history) else { return nil }
                freeze = .init(target: textures[index]!, scene: textures[scene]!, previous: textures[history]!)
                previous = index
            } else { previous = scene }
        }
        let cell = uniforms.pointee.cell_size.vector
        let padding = SIMD2(uniforms.pointee.grid_padding.w, uniforms.pointee.grid_padding.x)
        withUnsafeMutableBytes(of: &uniforms.pointee.scroll_rects) { boxes in
            withUnsafeMutableBytes(of: &uniforms.pointee.scroll_offsets) { shifts in
                motion.present(at: timestamp, rects: boxes.bindMemory(to: Float.self).baseAddress,
                               offsets: shifts.bindMemory(to: Float.self).baseAddress, cell: cell, padding: padding)
            }
        }
        if previous == nil { motion.reset() }
        uniforms.pointee.scroll_count = UInt32(motion.len)
        let repaint = redraw || key != next || scene == nil
        guard let current = repaint ? acquire(excluding: previous) : scene else { return nil }
        let retained = motion.len == 0 ? nil : previous
        return .init(current: textures[current]!, previous: textures[retained ?? current]!, freeze: freeze, repaint: repaint,
                     scene: current, history: retained, key: next)
    }

    func commit(_ plan: Plan, uniforms: UnsafePointer<FrameUniforms>, snapshot: Bool) {
        scene = plan.scene
        history = plan.history
        key = plan.key
        if !snapshot { presented = uniforms.pointee }
    }
}
