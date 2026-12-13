nonisolated enum KittyImageResult: UInt8 {
    case ok, tooLarge, outOfMemory, missingDimensions, oversizedDimensions, shortFrame, wrongLength, decompression, unsupported

    var message: StaticString? {
        switch self {
        case .ok: nil
        case .outOfMemory: "ENOMEM: out of memory"
        case .shortFrame: "ENODATA: insufficient data"
        case .missingDimensions: "EINVAL: dimensions required"
        case .oversizedDimensions: "EINVAL: dimensions too large"
        case .decompression: "EINVAL: decompression failed"
        case .unsupported: "EINVAL: unsupported format"
        default: "EINVAL: invalid data"
        }
    }
}

/// A pending upload owns its allocation until an exact-size payload moves into
/// the image. An allocation failure must leave the previous bytes usable.
nonisolated struct KittyImageBuffer {
    let state: UnsafeMutablePointer<KittyImageBufferStorage>
    let allocator: KittyImageAllocator

    func append(_ input: UnsafeBufferPointer<UInt8>, final: Bool = false) -> KittyImageResult {
        guard !input.isEmpty else { return .ok }
        let used = state.pointee.count
        guard input.count <= KittyImageLimits.byteLimit - used else { return .tooLarge }
        let needed = used + input.count
        if needed > state.pointee.capacity {
            let capacity = final ? needed : min(needed + needed / 2 + 128, KittyImageLimits.byteLimit)
            guard resize(capacity) else { return .outOfMemory }
        }
        (state.pointee.bytes + used).update(from: input.baseAddress!, count: input.count)
        state.pointee.count = needed
        return .ok
    }

    func replace(with owned: KittyImageBufferStorage) {
        if let bytes = state.pointee.bytes {
            allocator.releasePixels(bytes, state.pointee.capacity)
        }
        state.pointee = owned
    }

    private func resize(_ capacity: Int) -> Bool {
        if capacity == state.pointee.capacity { return true }
        guard let bytes = allocator.pixels(capacity) else { return false }
        let count = min(capacity, state.pointee.count)
        if count > 0 { bytes.initialize(from: state.pointee.bytes, count: count) }
        replace(with: .init(bytes: bytes, count: count, capacity: capacity))
        return true
    }

    func finish(_ image: inout KittyResidentImage, frame: Bool, peak: inout Int) -> KittyImageResult {
        peak = max(peak, state.pointee.capacity)
        if image.compression != 0 {
            let result = inflate(expected: image.pixelCountInBytes, peak: &peak)
            guard result == .ok else { return result }
            image.compression = 0
        }
        if image.format == KittyResidentImage.Format.png.rawValue {
            let result = decodePNG(&image, peak: &peak)
            guard result == .ok else { return result }
        }

        guard image.width > 0, image.height > 0 else { return .missingDimensions }
        guard image.width <= KittyImageLimits.dimensionLimit, image.height <= KittyImageLimits.dimensionLimit else {
            return .oversizedDimensions
        }
        guard let expected = image.pixelCountInBytes else { return .unsupported }
        if frame {
            guard state.pointee.count >= expected else { return .shortFrame }
            state.pointee.count = expected
        } else if state.pointee.count != expected {
            return .wrongLength
        }
        let previous = state.pointee.capacity
        guard resize(expected) else { return .outOfMemory }
        if previous != expected { peak = max(peak, previous + expected) }
        image.data = .init(pixels: state.pointee.bytes, byte_count: UInt64(expected))
        state.pointee = .init()
        return .ok
    }
}

private nonisolated extension KittyResidentImage {
    var pixelCountInBytes: Int? {
        guard width > 0, height > 0, width <= KittyImageLimits.dimensionLimit, height <= KittyImageLimits.dimensionLimit else { return nil }
        let depth: Int
        switch Format(rawValue: format) {
        case .rgb: depth = 3
        case .rgba: depth = 4
        case .grayAlpha: depth = 2
        case .gray: depth = 1
        default: return nil
        }
        return Int(width) * Int(height) * depth
    }
}
