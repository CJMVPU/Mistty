internal import MisttyImage

// Wuffs reads a closed source synchronously. No pointer into the input survives
// a decode. Charge scratch and output before transferring the final allocation.
nonisolated extension KittyImageBuffer {
    private var source: wuffs_base__io_buffer {
        var input = wuffs_base__io_buffer()
        input.data = wuffs_base__make_slice_u8(state.pointee.bytes, state.pointee.count)
        input.meta.wi = state.pointee.count
        input.meta.closed = true
        return input
    }

    private func withDecoder(
        _ size: Int, peak: inout Int, body: (OpaquePointer, Int, inout Int) -> KittyImageResult
    ) -> KittyImageResult {
        // The pixel allocator only promises byte alignment. Decoder records
        // contain native pointers and SIMD fields, so align the borrowed view.
        let bytes = size + 15
        guard let raw = allocator.pixels(bytes) else { return .outOfMemory }
        defer { allocator.releasePixels(raw, bytes) }
        let live = state.pointee.capacity + bytes
        peak = max(peak, live)
        let offset = (16 - (Int(bitPattern: raw) & 15)) & 15
        return body(OpaquePointer(raw + offset), live, &peak)
    }

    func inflate(expected: Int?, peak: inout Int) -> KittyImageResult {
        let size = sizeof__wuffs_zlib__decoder()
        return withDecoder(size, peak: &peak) { decoder, live, peak in
            guard wuffs_zlib__decoder__initialize(decoder, size, UInt64(WUFFS_VERSION), 0).repr == nil else {
                return .decompression
            }
            var input = source
            var output = wuffs_base__io_buffer()
            var scratch: UInt8 = 0
            defer {
                if let bytes = output.data.ptr { allocator.releasePixels(bytes, output.data.len) }
            }
            while output.data.len < KittyImageLimits.byteLimit {
                // Never trust the dimensions to request a large first allocation.
                // A raw transfer normally ends at exactly its pixel byte count.
                let bound = expected.flatMap { $0 > output.data.len ? $0 : nil } ?? KittyImageLimits.byteLimit
                let capacity = min(bound, max(65536, output.data.len * 2))
                guard let bytes = allocator.pixels(capacity) else { return .outOfMemory }
                peak = max(peak, live + output.data.len + capacity)
                if let previous = output.data.ptr {
                    bytes.initialize(from: previous, count: output.meta.wi)
                    allocator.releasePixels(previous, output.data.len)
                }
                output.data = wuffs_base__make_slice_u8(bytes, capacity)
                var status = withUnsafeMutablePointer(to: &scratch) { work in
                    wuffs_zlib__decoder__transform_io(decoder, &output, &input, wuffs_base__make_slice_u8(work, 1))
                }
                if status.repr == nil {
                    replace(with: .init(bytes: bytes, count: output.meta.wi, capacity: capacity))
                    output.data.ptr = nil
                    return .ok
                }
                guard wuffs_base__status__is_suspension(&status), output.meta.wi == capacity else { return .decompression }
            }
            return .decompression
        }
    }

    func decodePNG(_ image: inout KittyResidentImage, peak: inout Int) -> KittyImageResult {
        let size = sizeof__wuffs_png__decoder()
        return withDecoder(size, peak: &peak) { decoder, live, peak in
            guard wuffs_png__decoder__initialize(decoder, size, UInt64(WUFFS_VERSION), 0).repr == nil else { return .wrongLength }
            var input = source
            var config = wuffs_base__image_config()
            guard wuffs_png__decoder__decode_image_config(decoder, &config, &input).repr == nil else { return .wrongLength }
            let width = wuffs_base__pixel_config__width(&config.pixcfg)
            let height = wuffs_base__pixel_config__height(&config.pixcfg)
            let limit = KittyImageLimits.byteLimit - size - 15
            guard width > 0, height > 0, Int(width) <= limit / 4 / Int(height) else { return .tooLarge }
            let count = Int(width) * Int(height) * 4
            guard let work = Int(exactly: wuffs_png__decoder__workbuf_len(decoder).max_incl),
                  work <= limit - count else { return .tooLarge }
            guard width <= KittyImageLimits.dimensionLimit, height <= KittyImageLimits.dimensionLimit else {
                return .oversizedDimensions
            }
            guard let scratch = allocator.pixels(work) else { return .outOfMemory }
            defer { if work > 0 { allocator.releasePixels(scratch, work) } }
            peak = max(peak, live + work)
            guard let bytes = allocator.pixels(count) else { return .outOfMemory }
            peak = max(peak, live + work + count)
            wuffs_base__pixel_config__set(&config.pixcfg, WUFFS_BASE__PIXEL_FORMAT__RGBA_NONPREMUL,
                                         UInt32(WUFFS_BASE__PIXEL_SUBSAMPLING__NONE), width, height)
            var pixels = wuffs_base__pixel_buffer()
            let destination = wuffs_base__make_slice_u8(bytes, count)
            let workspace = wuffs_base__make_slice_u8(scratch, work)
            guard wuffs_base__pixel_buffer__set_from_slice(&pixels, &config.pixcfg, destination).repr == nil,
                  wuffs_png__decoder__decode_frame(decoder, &pixels, &input, WUFFS_BASE__PIXEL_BLEND__SRC, workspace, nil).repr == nil else {
                allocator.releasePixels(bytes, count)
                return .wrongLength
            }
            replace(with: .init(bytes: bytes, count: count, capacity: count))
            image.width = width
            image.height = height
            image.format = KittyResidentImage.Format.rgba.rawValue
            return .ok
        }
    }
}
