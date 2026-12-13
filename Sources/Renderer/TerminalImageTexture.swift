#if !MISTTY_REPLAY
import Metal
#endif
/// Owns the retained texture while a replacement is prepared and retried.
/// The image map owns the record and the CPU pixel generation until it is uploaded.
nonisolated struct TerminalImageTexture {
    let record: UnsafeMutablePointer<RenderImageRecord>

    func replace(with next: UnsafePointer<RenderImagePixels>?) {
        discardPixels()
        if let next {
            record.pointee.pending = next.pointee
            record.pointee.unloading = false
        } else {
            discardTexture()
        }
    }

    #if !MISTTY_REPLAY
    func sync(device: any MTLDevice) -> RenderImageStatus {
        if record.pointee.unloading {
            replace(with: nil)
            return RenderImageStatus.remove
        }
        guard record.pointee.pending.data != nil else { return RenderImageStatus.keep }
        if !TerminalImagePixels.prepare(&record.pointee.pending) {
            return RenderImageStatus.noMemory
        }
        let pixels = record.pointee.pending
        let length = Int(pixels.width) * Int(pixels.height) * 4
        guard let texture = TerminalGPUResources.makeTexture(device: device, kind: .image, width: Int(pixels.width), height: Int(pixels.height),
                                                            pixels: .init(start: pixels.data, count: length)) else { return .uploadFailed }
        discardPixels()
        discardTexture()
        record.pointee.texture = texture
        record.pointee.texel_bytes = length
        record.pointee.allocated_bytes = texture.allocatedSize
        return RenderImageStatus.keep
    }
    #endif

    private func discardPixels() {
        guard record.pointee.pending.data != nil else { return }
        TerminalImagePixels.release(record.pointee.pending)
        record.pointee.pending = .init()
        record.pointee.pending.pixel_format = PixelLayout.rgba
    }

    private func discardTexture() {
        #if !MISTTY_REPLAY
        record.pointee.texture = nil
        #endif
        record.pointee.texel_bytes = 0
        record.pointee.allocated_bytes = 0
    }
}
