import Foundation
import Metal

/// Encodes one pane pass into the submission slot borrowed from the renderer.
nonisolated struct TerminalRenderPass {
    let encoder: any MTL4RenderCommandEncoder
    private let arguments: any MTL4ArgumentTable
    private let residency: any MTLResidencySet
    private let retained: NSMutableSet
    private let viewport: MTLViewport?
    private let clip: MTLScissorRect

    init?(buffer: any MTL4CommandBuffer, arguments: any MTL4ArgumentTable, residency: any MTLResidencySet,
          retained: NSMutableSet, target: any MTLTexture, clear: Bool, viewport: MTLViewport?, clip: MTLScissorRect?) {
        let descriptor = MTL4RenderPassDescriptor()
        let color = descriptor.colorAttachments[0]!
        color.texture = target
        color.loadAction = clear ? .clear : .load
        color.storeAction = .store
        color.clearColor = .init(red: 0, green: 0, blue: 0, alpha: 0)
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: descriptor) else { return nil }
        self.encoder = encoder
        self.arguments = arguments
        self.residency = residency
        self.retained = retained
        self.viewport = viewport
        self.clip = clip ?? .init(x: 0, y: 0, width: target.width, height: target.height)
        retain(target)
        encoder.barrier(afterQueueStages: .all, beforeStages: [.vertex, .fragment], visibilityOptions: .device)
        if let viewport { encoder.setViewport(viewport) }
        if let clip { encoder.setScissorRect(clip) }
    }

    struct Draw {
        let pipeline: any MTLRenderPipelineState
        var uniforms, instances, backgrounds: (any MTLBuffer)?
        var texture0, texture1: (any MTLTexture)?
        var offset: UInt64 = 0
        var count: Int = 1
        var quad = false
        var scissor: MTLScissorRect?
    }

    func draw(_ draw: Draw) {
        guard draw.count > 0 else { return }
        if let scissor = draw.scissor {
            guard let visible = visibleScissor(scissor) else { return }
            encoder.setScissorRect(visible)
        }
        defer { if draw.scissor != nil { encoder.setScissorRect(clip) } }
        retained.add(draw.pipeline)
        encoder.setRenderPipelineState(draw.pipeline)
        bind(draw.instances, index: 0, offset: draw.offset)
        bind(draw.uniforms, index: 1)
        bind(draw.backgrounds, index: 2)
        bind(draw.texture0, index: 0)
        bind(draw.texture1, index: 1)
        encoder.setArgumentTable(arguments, stages: [.vertex, .fragment])
        encoder.drawPrimitives(primitiveType: draw.quad ? .triangleStrip : .triangle, vertexStart: 0,
                               vertexCount: draw.quad ? 4 : 3, instanceCount: draw.count)
    }

    private func retain(_ resource: any MTLAllocation) {
        retained.add(resource)
        residency.addAllocation(resource)
    }

    private func bind(_ buffer: (any MTLBuffer)?, index: Int, offset: UInt64 = 0) {
        guard let buffer else { return }
        retain(buffer)
        arguments.setAddress(buffer.gpuAddress + offset, index: index)
    }

    private func bind(_ texture: (any MTLTexture)?, index: Int) {
        guard let texture else { return }
        retain(texture)
        arguments.setTexture(texture.gpuResourceID, index: index)
    }

    private func visibleScissor(_ local: MTLScissorRect) -> MTLScissorRect? {
        guard let viewport else { return local }
        // A pane can extend beyond the window's left or top edge.
        let x = Int(viewport.originX) + local.x
        let y = Int(viewport.originY) + local.y
        let left = max(x, clip.x)
        let top = max(y, clip.y)
        let right = min(x + local.width, clip.x + clip.width)
        let bottom = min(y + local.height, clip.y + clip.height)
        guard right > left, bottom > top else { return nil }
        return .init(x: left, y: top, width: right - left, height: bottom - top)
    }
}
