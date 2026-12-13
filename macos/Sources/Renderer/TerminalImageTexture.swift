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

    func sync(device: UnsafeMutableRawPointer, resources: RenderImageResources) -> UInt8 {
        if record.pointee.unloading {
            replace(with: nil)
            return RenderImageStatus.remove
        }
        guard record.pointee.pending.data != nil else { return RenderImageStatus.keep }
        if !TerminalImagePixels.prepare(&record.pointee.pending) {
            return RenderImageStatus.noMemory
        }
        let pixels = record.pointee.pending
        guard let texture = resources.makeImage(device, pixels) else { return RenderImageStatus.uploadFailed }
        discardPixels()
        discardTexture()
        record.pointee.texture = texture.texture
        record.pointee.release = resources.release
        record.pointee.texel_bytes = Int(pixels.width) * Int(pixels.height) * texture.bytes_per_pixel
        record.pointee.allocated_bytes = texture.allocated_bytes
        return RenderImageStatus.keep
    }

    private func discardPixels() {
        guard record.pointee.pending.data != nil else { return }
        TerminalImagePixels.release(record.pointee.pending)
        record.pointee.pending = .init()
        record.pointee.pending.pixel_format = PixelLayout.rgba
    }

    private func discardTexture() {
        guard let texture = record.pointee.texture else { return }
        record.pointee.release(texture)
        record.pointee.texture = nil
        record.pointee.release = nil
        record.pointee.texel_bytes = 0
        record.pointee.allocated_bytes = 0
    }
}
