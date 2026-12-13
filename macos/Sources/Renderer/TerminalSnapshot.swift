import Foundation
import ImageIO
import Metal
import Synchronization
import UniformTypeIdentifiers

/// Independent readback resources. Each pane creates its queue only on the first request.
nonisolated final class TerminalSnapshotRenderer: Sendable {
    private let queue = Mutex<(any MTL4CommandQueue)?>(nil)

    var queueCount: UInt64 { queue.withLock { $0 == nil ? 0 : 1 } }

    struct Targets {
        let queue: any MTL4CommandQueue
        let target: any MTLTexture
        let scaled: (any MTLTexture)?

        var image: CGImage? {
            let texture = scaled ?? target
            guard let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) else { return nil }
            let rowBytes = texture.width * 4
            var pixels = Data(count: rowBytes * texture.height)
            pixels.withUnsafeMutableBytes { buffer in
                texture.getBytes(buffer.baseAddress!, bytesPerRow: rowBytes,
                    from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
            }
            guard let provider = CGDataProvider(data: pixels as CFData) else { return nil }
            return CGImage(width: texture.width, height: texture.height,
                bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes, space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)
                    .union(.byteOrder32Little), provider: provider, decode: nil,
                shouldInterpolate: true, intent: .relativeColorimetric)
        }
    }

    static func dimensions(width: UInt32, height: UInt32, limit: UInt32) -> (width: Int, height: Int) {
        let longest = max(width, height)
        guard limit > 0, longest > limit else { return (Int(width), Int(height)) }
        func scaled(_ n: UInt32) -> Int { max(1, Int(UInt64(n) * UInt64(limit) / UInt64(longest))) }
        return (scaled(width), scaled(height))
    }

    func prepare(width: UInt32, height: UInt32, format: MTLPixelFormat, limit: UInt32) -> Targets? {
        guard width > 0, height > 0 else { return nil }
        guard let queue = queue.withLock({ cached in
            if cached == nil { cached = MTLCreateSystemDefaultDevice()?.makeMTL4CommandQueue() }
            return cached
        }) else { return nil }
        let size = Self.dimensions(width: width, height: height, limit: limit)
        func texture(_ width: Int, _ height: Int, shared: Bool) -> (any MTLTexture)? {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format,
                width: width, height: height, mipmapped: false)
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = shared ? .shared : .private
            return queue.device.makeTexture(descriptor: descriptor)
        }
        let scale = size.width != Int(width) || size.height != Int(height)
        guard let target = texture(Int(width), Int(height), shared: !scale) else { return nil }
        if scale {
            guard let scaled = texture(size.width, size.height, shared: true) else { return nil }
            return Targets(queue: queue, target: target, scaled: scaled)
        }
        return Targets(queue: queue, target: target, scaled: nil)
    }

    static func png(_ image: CGImage) -> Data? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: image.width * 4, space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setRenderingIntent(.relativeColorimetric)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let converted = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, converted, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
