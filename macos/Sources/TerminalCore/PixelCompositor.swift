import Darwin

nonisolated enum PixelCompositor {
    /// Reorder or expand channels without changing alpha or the RGB of transparent pixels.
    static func rgba(output: UnsafeMutableRawPointer, input: UnsafePointer<UInt8>, pixels: Int, format: UInt8) {
        guard pixels > 0 else { return }
        let bytes = output.assumingMemoryBound(to: UInt8.self)
        switch format {
        case PixelLayout.gray:
            for i in 0..<pixels {
                let value = UInt32(input[i]) * 0x010101 | 0xff000000
                output.storeBytes(of: value, toByteOffset: i * 4, as: UInt32.self)
            }
        case PixelLayout.grayAlpha:
            for i in 0..<pixels {
                let value = UInt32(input[i * 2]) * 0x010101 | (UInt32(input[i * 2 + 1]) << 24)
                output.storeBytes(of: value, toByteOffset: i * 4, as: UInt32.self)
            }
        case PixelLayout.rgb:
            for i in 0..<pixels {
                bytes[4 * i] = input[3 * i]
                bytes[4 * i + 1] = input[3 * i + 1]
                bytes[4 * i + 2] = input[3 * i + 2]
                bytes[4 * i + 3] = 255
            }
        case PixelLayout.rgba: output.copyMemory(from: input, byteCount: pixels * 4)
        case PixelLayout.bgr:
            for i in 0..<pixels {
                bytes[4 * i] = input[3 * i + 2]
                bytes[4 * i + 1] = input[3 * i + 1]
                bytes[4 * i + 2] = input[3 * i]
                bytes[4 * i + 3] = 255
            }
        case PixelLayout.bgra:
            for i in 0..<pixels {
                bytes[4 * i] = input[4 * i + 2]
                bytes[4 * i + 1] = input[4 * i + 1]
                bytes[4 * i + 2] = input[4 * i]
                bytes[4 * i + 3] = input[4 * i + 3]
            }
        default: preconditionFailure("Unsupported pixel layout")
        }
    }

    static func fill(_ output: UnsafeMutableRawPointer, count: Int, color: UInt32) {
        guard count > 0 else { return }
        if count == 4 {
            output.storeBytes(of: color.bigEndian, as: UInt32.self)
        } else if color == 0 {
            memset(output, 0, count)
        } else {
            var pattern = color.bigEndian
            memset_pattern4(output, &pattern, count - count % 4)
        }
    }

    static func compose(output: UnsafeMutableRawPointer, input: UnsafeRawPointer, rect: KittyBlitRect, overwrite: Bool) {
        guard rect.dst_x < rect.dst_stride, rect.dst_y < rect.dst_height else { return }
        let width = Int(min(rect.width, rect.dst_stride - rect.dst_x))
        let height = Int(min(rect.height, rect.dst_height - rect.dst_y))
        guard width > 0, height > 0 else { return }
        let destinationStride = Int(rect.dst_stride) * 4
        let sourceStride = Int(rect.src_stride) * 4
        var destination = output + Int(rect.dst_y) * destinationStride + Int(rect.dst_x) * 4
        var source = input + Int(rect.src_y) * sourceStride + Int(rect.src_x) * 4
        if overwrite && width >= 64 && width * 4 == sourceStride && sourceStride == destinationStride {
            memcpy(destination, source, height * sourceStride)
            return
        }
        for _ in 0..<height {
            if overwrite {
                memcpy(destination, source, width * 4)
            } else {
                for x in 0..<width {
                    let offset = x * 4
                    let top = source.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
                    let base = destination.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
                    destination.storeBytes(of: sourceOver(top, base), toByteOffset: offset, as: UInt32.self)
                }
            }
            destination += destinationStride
            source += sourceStride
        }
    }

    /// Match Wuffs' staged 16-bit integer rounding and preserve hidden RGB for a transparent base.
    private static func sourceOver(_ source: UInt32, _ base: UInt32) -> UInt32 {
        let baseAlpha = (base >> 24) * 257
        let sourceAlpha = (source >> 24) * 257
        if baseAlpha == 0 || sourceAlpha == 65535 { return source }
        // One alpha operand in each product is an 8-bit value expanded by 257.
        // Cancel that factor against 65535 while preserving each integer division.
        let inverse = 255 - (source >> 24)
        if baseAlpha == 65535 {
            func channel(_ shift: UInt32) -> UInt32 {
                let top = (source >> shift) & 255
                let bottom = (base >> shift) & 255
                let mixed = (top &* (source >> 24) &+ bottom &* inverse) &* 257
                return ((mixed / 255) >> 8) << shift
            }
            return 0xff000000 | channel(16) | channel(8) | channel(0)
        }
        let alpha = sourceAlpha &+ (baseAlpha &* inverse) / 255
        // Round the 32-bit fixed-point scale up. For any 16-bit channel the
        // error is below 65535/2^32, smaller than the minimum fraction 1/alpha.
        // Truncation is exact, with one division shared across RGB.
        let scale = ((UInt64(65535) << 32) + UInt64(alpha) - 1) / UInt64(alpha)

        func channel(_ shift: UInt32) -> UInt32 {
            let sourceColor = (source >> shift) & 255
            let baseColor = (base >> shift) & 255
            let premultiplied = baseColor &* baseAlpha / 255
            let blended = ((sourceColor &* sourceAlpha) &+ (premultiplied &* inverse)) / 255
            return UInt32((UInt64(blended) &* scale) >> 40) << shift
        }
        return ((alpha >> 8) << 24) | channel(16) | channel(8) | channel(0)
    }
}
