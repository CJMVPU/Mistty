import Metal

nonisolated enum TerminalGPUResources {
    enum TextureKind {
        case glyphMask, colorGlyph, image, content, linearContent

        var format: MTLPixelFormat {
            switch self {
            case .glyphMask: .r8Unorm
            case .colorGlyph, .linearContent: .bgra8Unorm_srgb
            case .image: .rgba8Unorm_srgb
            case .content: .bgra8Unorm
            }
        }

        var renderTarget: Bool { self == .content || self == .linearContent }
        var bytesPerPixel: Int { self == .glyphMask ? 1 : 4 }
    }

    /// The mapping and capacity remain valid for the lifetime of this shared Metal buffer.
    struct MappedBuffer {
        let buffer: any MTLBuffer
        let address: UnsafeMutableRawPointer
        let capacity: Int

        init?(device: any MTLDevice, bytes: Int, growing: Bool = false) {
            guard bytes > 0, bytes <= device.maxBufferLength else { return nil }
            let capacity = growing && bytes <= device.maxBufferLength / 2 ? bytes * 2 : bytes
            guard let buffer = device.makeBuffer(length: capacity, options: [.storageModeShared, .cpuCacheModeWriteCombined]) else { return nil }
            self.buffer = buffer
            self.address = buffer.contents()
            self.capacity = buffer.length
        }
    }

    static func makeTexture(device: any MTLDevice, kind: TextureKind, width: Int, height: Int,
                            pixels: UnsafeRawBufferPointer) -> (any MTLTexture)? {
        let maximum: Int
        if device.supportsFamily(.apple10) {
            maximum = 32_768
        } else if device.supportsFamily(.apple3) {
            maximum = 16_384
        } else {
            maximum = 8_192
        }
        guard width > 0, height > 0, width <= maximum, height <= maximum else { return nil }
        let stride = width * kind.bytesPerPixel
        if pixels.baseAddress != nil && (kind.renderTarget || pixels.count != stride * height) { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: kind.format, width: width, height: height, mipmapped: false)
        descriptor.resourceOptions = kind.renderTarget ? .storageModePrivate : [.storageModeShared, .cpuCacheModeWriteCombined]
        descriptor.usage = kind.renderTarget ? [.shaderRead, .renderTarget] : .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        if let base = pixels.baseAddress {
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: base, bytesPerRow: stride)
        }
        return texture
    }

    /// The source keeps its full atlas row stride. Regions are streamed from
    /// the caller's change journal without allocating an intermediate array.
    static func upload<Regions: Sequence>(texture: any MTLTexture, pixels: UnsafeRawBufferPointer,
                                          regions: Regions) -> Int? where Regions.Element == MTLRegion {
        guard texture.storageMode == .shared, let base = pixels.baseAddress else { return nil }
        let bpp = texture.pixelFormat == .r8Unorm ? 1 : 4
        let stride = texture.width * bpp
        guard pixels.count == stride * texture.height else { return nil }
        var written = 0
        for region in regions {
            let x = region.origin.x
            let y = region.origin.y
            let width = region.size.width
            let height = region.size.height
            guard x >= 0, y >= 0, width > 0, height > 0, x <= texture.width - width, y <= texture.height - height else { return nil }
            let source = base.advanced(by: y * stride + x * bpp)
            texture.replace(region: region, mipmapLevel: 0, withBytes: source, bytesPerRow: stride)
            written += width * height * bpp
        }
        return written
    }
}
