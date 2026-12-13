import Metal

/// The terminal supplies prepared instance buffers and dirty state. This plan
/// owns the GPU pass order and the placement of every terminal layer.
nonisolated struct TerminalFramePlan {
    struct Freeze {
        let target, scene, previous: any MTLTexture
    }

    struct Image {
        let texture: any MTLTexture
        let byteOffset: UInt64
    }

    struct Overlay {
        static let empty = Self(start: 0, count: 0, cursorSlots: false, scissor: nil)

        let start, count: Int
        let cursorSlots: Bool
        let scissor: MTLScissorRect?
    }

    enum Cursor { case none, belowText, aboveText }

    let pipelines: TerminalPipelines
    let target, scene, previous: any MTLTexture
    let freeze: Freeze?
    let readback, wallpaper: (any MTLTexture)?
    let uniforms, contentUniforms, historyUniforms: any MTLBuffer
    let glyphs, backgrounds, wallpaperInstances, imageInstances: any MTLBuffer
    let grayscale, color: any MTLTexture
    let viewport: MTLViewport?
    let clip: MTLScissorRect?
    let overlay: Overlay
    let cursor: Cursor
    let glyphCount: Int
    let sceneDirty, clearTarget, drawBaseColor: Bool

    func encode<Images: RandomAccessCollection>(in slot: TerminalFrameSlot, images: Images,
                                                belowBackgroundEnd: Int, belowTextEnd: Int) -> Bool
    where Images.Element == Image?, Images.Index == Int {
        func render(_ target: any MTLTexture, clear: Bool, pane: Bool = false, _ body: (TerminalRenderPass) -> Void) -> Bool {
            guard let pass = slot.renderPass(target: target, clear: clear, viewport: pane ? viewport : nil,
                                             clip: pane ? clip : nil) else { return false }
            body(pass)
            pass.encoder.endEncoding()
            return true
        }

        func drawImages(_ pass: TerminalRenderPass, _ range: Range<Int>, _ uniforms: any MTLBuffer) {
            for case let image? in images[range] {
                pass.draw(.init(pipeline: pipelines.image, uniforms: uniforms, instances: imageInstances,
                                texture0: image.texture, offset: image.byteOffset, quad: true))
            }
        }

        func text(_ pass: TerminalRenderPass, uniforms: any MTLBuffer, offset: Int, count: Int, scissor: MTLScissorRect? = nil) {
            pass.draw(.init(pipeline: pipelines.cellText, uniforms: uniforms, instances: glyphs, backgrounds: backgrounds,
                            texture0: grayscale, texture1: color, offset: UInt64(offset * TerminalPipelines.glyphStride),
                            count: count, quad: true, scissor: scissor))
        }

        if let freeze, !render(freeze.target, clear: true, { pass in
            pass.draw(.init(pipeline: pipelines.scrollCompose, uniforms: historyUniforms,
                            texture0: freeze.scene, texture1: freeze.previous))
        }) { return false }

        if sceneDirty, !render(scene, clear: true, { pass in
            if drawBaseColor {
                pass.draw(.init(pipeline: pipelines.backgroundColor, uniforms: contentUniforms, backgrounds: backgrounds))
            }
            drawImages(pass, 0..<belowBackgroundEnd, contentUniforms)
            pass.draw(.init(pipeline: pipelines.cellBackground, uniforms: contentUniforms, backgrounds: backgrounds))
            drawImages(pass, belowBackgroundEnd..<belowTextEnd, contentUniforms)
            text(pass, uniforms: contentUniforms, offset: 0, count: glyphCount)
        }) { return false }

        guard render(target, clear: clearTarget, pane: true, { pass in
            if let wallpaper {
                pass.draw(.init(pipeline: pipelines.backgroundImage, uniforms: uniforms, instances: wallpaperInstances, texture0: wallpaper))
            }
            pass.draw(.init(pipeline: pipelines.scrollPresent, uniforms: uniforms, texture0: scene, texture1: previous))
            if cursor == .belowText { pass.draw(.init(pipeline: pipelines.smoothCursor, uniforms: uniforms)) }
            if overlay.cursorSlots { text(pass, uniforms: uniforms, offset: 0, count: 1, scissor: overlay.scissor) }
            text(pass, uniforms: uniforms, offset: overlay.start, count: overlay.count, scissor: overlay.scissor)
            if overlay.cursorSlots { text(pass, uniforms: uniforms, offset: max(0, glyphCount - 1), count: 1, scissor: overlay.scissor) }
            if cursor == .aboveText { pass.draw(.init(pipeline: pipelines.smoothCursor, uniforms: uniforms)) }
            drawImages(pass, belowTextEnd..<images.endIndex, uniforms)
        }) else { return false }

        guard let readback else { return true }
        return render(readback, clear: false) { pass in
            pass.draw(.init(pipeline: pipelines.snapshotScale, texture0: target))
        }
    }
}
