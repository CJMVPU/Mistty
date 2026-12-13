import Metal

/// Metal reads an aligned float followed by a packed position, fit and repeat byte.
nonisolated struct FrameWallpaper {
    var opacity: Float = 1
    var info: UInt8 = 4
}

nonisolated struct FrameParameterInput {
    let uniforms: UnsafeMutablePointer<FrameUniforms>?
    let wallpaper: FrameWallpaper
    let placements: UnsafePointer<FrameImagePlacement>?
    let placement_count: Int
    let placement_revision, wallpaper_revision: UInt64
}

/// Constants and image instances belong to the reserved frame until its GPU feedback arrives.
nonisolated final class TerminalFrameParameters {
    /// Metal's vertex descriptor consumes five float2 values in 40 consecutive bytes.
    struct ImageInstance {
        var grid, offset, sourceOrigin, sourceSize, destination: SIMD2<Float>

        init(_ placement: FrameImagePlacement) {
            grid = .init(Float(placement.x), Float(placement.y))
            offset = .init(Float(placement.cell_offset_x), Float(placement.cell_offset_y))
            sourceOrigin = .init(Float(placement.source_x), Float(placement.source_y))
            sourceSize = .init(Float(placement.source_width), Float(placement.source_height))
            destination = .init(Float(placement.width), Float(placement.height))
        }
    }

    private let device: any MTLDevice
    let uniforms, content, history, wallpaper: TerminalGPUResources.MappedBuffer
    private(set) var images: TerminalGPUResources.MappedBuffer
    private var placementRevision, wallpaperRevision: UInt64?

    init?(device: any MTLDevice) {
        func buffer(_ bytes: Int) -> TerminalGPUResources.MappedBuffer? {
            TerminalGPUResources.MappedBuffer(device: device, bytes: bytes)
        }
        let length = MemoryLayout<FrameUniforms>.stride
        guard let uniforms = buffer(length), let content = buffer(length), let history = buffer(length),
              let wallpaper = buffer(MemoryLayout<FrameWallpaper>.stride),
              let images = buffer(MemoryLayout<ImageInstance>.stride) else { return nil }
        self.device = device
        self.uniforms = uniforms
        self.content = content
        self.history = history
        self.wallpaper = wallpaper
        self.images = images
    }

    func update(_ input: FrameParameterInput, sceneDirty: Bool, previous: FrameUniforms? = nil) -> Bool {
        guard let source = input.uniforms else { return false }
        if placementRevision != input.placement_revision {
            guard updateImages(input) else { return false }
            placementRevision = input.placement_revision
        }
        let length = MemoryLayout<FrameUniforms>.stride
        uniforms.address.copyMemory(from: source, byteCount: length)
        if sceneDirty {
            let address = content.address
            address.copyMemory(from: source, byteCount: length)
            let value = address.assumingMemoryBound(to: FrameUniforms.self)
            value.pointee.target_origin = .init()
            value.pointee.scroll_mode = 1
            value.pointee.scroll_count = 0
        }
        if var previous {
            let address = history.address
            previous.target_origin = .init()
            address.storeBytes(of: previous, as: FrameUniforms.self)
        }
        if wallpaperRevision != input.wallpaper_revision {
            wallpaper.address.storeBytes(of: input.wallpaper, as: FrameWallpaper.self)
            wallpaperRevision = input.wallpaper_revision
        }
        return true
    }

    private func updateImages(_ input: FrameParameterInput) -> Bool {
        guard input.placement_count > 0 else { return true }
        let (bytes, overflow) = input.placement_count.multipliedReportingOverflow(by: MemoryLayout<ImageInstance>.stride)
        guard !overflow, let placements = input.placements else { return false }
        if bytes > images.capacity {
            guard let next = TerminalGPUResources.MappedBuffer(device: device, bytes: bytes, growing: true) else { return false }
            images = next
        }
        let instances = images.address.assumingMemoryBound(to: ImageInstance.self)
        for index in 0..<input.placement_count { instances[index] = ImageInstance(placements[index]) }
        return true
    }
}
