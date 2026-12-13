import GhosttyKit
import Metal

extension Ghostty {
    nonisolated static let resourceAPI = ghostty_metal_resources_s(
        bgra: UInt32(MTLPixelFormat.bgra8Unorm.rawValue),
        bgra_srgb: UInt32(MTLPixelFormat.bgra8Unorm_srgb.rawValue),
        release: { @Sendable pointer in
            if let pointer { Unmanaged<AnyObject>.fromOpaque(pointer).release() }
        },
        texture: { @Sendable raw, kind, width, height, pixels, length, result in
            guard let device: any MTLDevice = metalObject(raw), let result, let kind = TerminalGPUResources.TextureKind(kind),
                  length >= 0, pixels != nil || length == 0,
                  let texture = TerminalGPUResources.makeTexture(device: device, kind: kind, width: width, height: height,
                                                                 pixels: .init(start: pixels, count: length)) else { return false }
            result.pointee = .init(texture: Unmanaged.passRetained(texture as AnyObject).toOpaque(),
                                  allocated_bytes: texture.allocatedSize, bytes_per_pixel: kind.bytesPerPixel)
            return true
        }
    )
}

nonisolated func metalObject<T>(_ pointer: UnsafeMutableRawPointer?) -> T? {
    guard let pointer else { return nil }
    return Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue() as? T
}

private extension TerminalGPUResources.TextureKind {
    nonisolated init?(_ kind: ghostty_metal_texture_kind_e) {
        switch kind {
        case GHOSTTY_METAL_GLYPH_MASK: self = .glyphMask
        case GHOSTTY_METAL_COLOR_GLYPH: self = .colorGlyph
        case GHOSTTY_METAL_IMAGE: self = .image
        default: return nil
        }
    }
}
