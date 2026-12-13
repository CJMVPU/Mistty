import Foundation
import Metal
import OSLog
internal import MisttyImage

/// Only a successful decode replaces the active image. A failed upload keeps
/// both the new pixels and the last good texture for a subsequent frame.
nonisolated final class TerminalWallpaper {
    struct Style: Equatable {
        var path: String?
        var optional = false
        var opacity: Float = 1
        var position: UInt8 = 4
        var fit: UInt8 = 0
        var tiled = false

        var constants: FrameWallpaper {
            .init(opacity: opacity, info: (position == 9 ? 4 : position) | (fit << 4) | (tiled ? 64 : 0))
        }
    }

    struct Frame {
        var texture: (any MTLTexture)?
        var constants = FrameWallpaper()
        var revision: UInt64 = 0
    }

    private struct Pixels {
        let width, height: Int
        let data: Data
    }

    private let lock = NSLock()
    private var style = Style()
    private var frame = Frame()
    private var pending: Pixels?
    private var failed = false
    private var peak = 0

    /// Style updates are serialized by the pane worker. Snapshots and diagnostic
    /// readers can continue borrowing the previous frame during file I/O.
    func configure(_ next: Style) {
        let reload = lock.withLock { failed || next.path != style.path || next.optional != style.optional }
        var maximum = 0
        let decoded = reload ? next.path.flatMap { Self.load($0, peak: &maximum) } : nil
        lock.withLock {
            if style != next || reload {
                frame.constants = next.constants
                frame.revision &+= 1
            }
            style = next
            guard reload else { return }
            peak = max(peak, maximum)
            failed = next.path != nil && decoded == nil
            if let decoded { pending = decoded }
            if next.path == nil {
                pending = nil
                frame.texture = nil
            }
            if failed { Logger(subsystem: "Mistty", category: "renderer").warning("Background image could not be decoded") }
        }
    }

    func prepare(device: any MTLDevice) -> Frame? {
        lock.withLock {
            if let pending {
                let texture = pending.data.withUnsafeBytes { bytes in
                    TerminalGPUResources.makeTexture(device: device, kind: .image, width: pending.width, height: pending.height, pixels: bytes)
                }
                guard let texture else { return nil }
                frame.texture = texture
                self.pending = nil
            }
            return frame
        }
    }

    func sample(_ usage: inout TerminalRendererResources) {
        lock.withLock {
            usage.cpuBackgroundLoadPeakBytes = UInt64(peak)
            usage.cpuBackgroundPendingBytes = UInt64(pending?.data.count ?? 0)
            usage.gpuBackgroundAllocatedBytes = UInt64(frame.texture?.allocatedSize ?? 0)
        }
    }

    private static func load(_ path: String, peak: inout Int) -> Pixels? {
        let encodedLimit = 64 * 1024 * 1024
        guard path.hasPrefix("/"), let file = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? file.close() }
        guard var data = try? file.read(upToCount: encodedLimit + 1), !data.isEmpty, data.count <= encodedLimit else { return nil }
        let count = data.count
        peak = count
        let png = data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10])
        guard png || data.starts(with: [255, 216]) else { return nil }
        return data.withUnsafeMutableBytes { source in
            let size = png ? sizeof__wuffs_png__decoder() : sizeof__wuffs_jpeg__decoder()
            guard let raw = malloc(size) else { return nil }
            defer { free(raw) }
            peak += size
            let decoder = OpaquePointer(raw)
            let initialize = png ? wuffs_png__decoder__initialize : wuffs_jpeg__decoder__initialize
            let readConfig = png ? wuffs_png__decoder__decode_image_config : wuffs_jpeg__decoder__decode_image_config
            let length = png ? wuffs_png__decoder__workbuf_len : wuffs_jpeg__decoder__workbuf_len
            let decode = png ? wuffs_png__decoder__decode_frame : wuffs_jpeg__decoder__decode_frame
            var input = wuffs_base__io_buffer()
            input.data = wuffs_base__make_slice_u8(source.baseAddress!.assumingMemoryBound(to: UInt8.self), count)
            input.meta.wi = count
            input.meta.closed = true
            var config = wuffs_base__image_config()
            guard initialize(decoder, size, UInt64(WUFFS_VERSION), 0).repr == nil,
                  readConfig(decoder, &config, &input).repr == nil else { return nil }
            let width = wuffs_base__pixel_config__width(&config.pixcfg)
            let height = wuffs_base__pixel_config__height(&config.pixcfg)
            let limit = 256 * 1024 * 1024
            guard width > 0, height > 0, Int(width) <= limit / 4 / Int(height),
                  let work = Int(exactly: length(decoder).max_incl), work <= limit,
                  let scratch = malloc(max(work, 1)) else { return nil }
            defer { free(scratch) }
            let bytes = Int(width) * Int(height) * 4
            guard let output = malloc(bytes) else { return nil }
            peak += bytes + work
            wuffs_base__pixel_config__set(&config.pixcfg, WUFFS_BASE__PIXEL_FORMAT__RGBA_NONPREMUL,
                                         UInt32(WUFFS_BASE__PIXEL_SUBSAMPLING__NONE), width, height)
            var pixels = wuffs_base__pixel_buffer()
            let destination = wuffs_base__make_slice_u8(output.assumingMemoryBound(to: UInt8.self), bytes)
            let workspace = wuffs_base__make_slice_u8(scratch.assumingMemoryBound(to: UInt8.self), work)
            guard wuffs_base__pixel_buffer__set_from_slice(&pixels, &config.pixcfg, destination).repr == nil,
                  decode(decoder, &pixels, &input, WUFFS_BASE__PIXEL_BLEND__SRC, workspace, nil).repr == nil else {
                free(output)
                return nil
            }
            return Pixels(width: Int(width), height: Int(height), data: Data(bytesNoCopy: output, count: bytes, deallocator: .free))
        }
    }
}
