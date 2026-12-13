nonisolated enum RenderImageStatus {
    static let keep = UInt8(TerminalLimits.renderImageKeep)
    static let remove = UInt8(TerminalLimits.renderImageRemove)
    static let noMemory = UInt8(TerminalLimits.renderImageNoMemory)
    static let uploadFailed = UInt8(TerminalLimits.renderImageUploadFailed)
}

extension RenderImageResources {
    nonisolated func makeImage(_ device: UnsafeMutableRawPointer, _ pixels: RenderImagePixels) -> RenderImageTexture? {
        var result = RenderImageTexture()
        let width = Int(pixels.width), height = Int(pixels.height)
        guard texture(device, MisttyGPUTextureKind.image, width, height, pixels.data, width * height * 4, &result) else { return nil }
        return result
    }
}
