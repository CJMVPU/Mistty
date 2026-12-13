nonisolated struct KittyFrameTransaction {
    let command: KittyFrameCommand
    let upload: KittyExecution
    var store: KittyImageStore { upload.store }

    func run() {
        let id = command.transmission.image_id, number = command.transmission.image_number
        let visit = upload.visit
        let load = upload.load
        visit.pointee.reply.frame = upload.pending?.pointee.reply.frame ?? command.edit_frame
        if let pending = upload.pending {
            guard upload.append(to: pending) else { return }
            if visit.pointee.request.more {
                visit.pointee.reply = .init()
                return
            }
            upload.take(pending)
        } else {
            guard id != 0 || number != 0 else { return reject("EINVAL: image ID or number required") }
            guard let image = store.resolve(id, number: number) else { return reject("ENOENT: image not found") }
            visit.pointee.reply.id = image.pointee.id
            guard upload.begin(command.transmission) else { return }
            load.pointee.has_frame = true
            load.pointee.frame = command
            load.pointee.generation = image.pointee.generation
            load.pointee.reply.id = image.pointee.id
            if visit.pointee.request.more {
                upload.hold()
                return
            }
        }
        visit.pointee.reply = load.pointee.reply
        guard let target = store.resolve(id, number: number)?.pointee, target.generation == load.pointee.generation else {
            return reject("ENOENT: image not found")
        }
        guard target.data.pixels != nil else { return reject("EINVAL: image data incomplete") }
        guard upload.complete() else { return }
        let source = load.pointer(to: \.image)!
        guard source.pointee.width <= target.width, source.pointee.height <= target.height else {
            return reject("EINVAL: frame dimensions exceed image")
        }
        if source.pointee.format != KittyResidentImage.Format.rgba.rawValue {
            guard let rgba = source.pointee.copyRGBA(using: store.allocator) else { return reject("ENOMEM: out of memory") }
            free(source.pointee.data)
            source.pointee.data = rgba
            source.pointee.format = KittyResidentImage.Format.rgba.rawValue
        }
        finish(target, source: source.pointee)
    }

    private func finish(_ target: KittyResidentImage, source: KittyResidentImage) {
        let allocator = store.allocator, limit = store.budget.pointee.limit
        guard let growth = target.rgbaGrowth(limit: limit) else { return reject("ENOMEM: out of memory") }
        let next = UInt64(target.frameCount) + 1
        let requested = command.edit_frame == 0 ? next : min(next, UInt64(command.edit_frame))
        guard let number = UInt32(exactly: requested) else { return budgetFailure(creating: true) }
        upload.visit.pointee.reply.frame = number
        let creating = requested == next
        guard !creating || command.create_frame < next else { return reject("EINVAL: base frame not found") }

        let pixelCount = UInt64(target.width) * UInt64(target.height)
        guard !creating || pixelCount <= UInt64(Int.max / 4) else { return budgetFailure(creating: true) }
        let bytes = creating ? Int(pixelCount) * 4 : 0
        let oldSize = target.reservedBytes
        let (additional, overflow) = growth.addingReportingOverflow(UInt64(bytes))
        guard !overflow && additional <= limit && oldSize <= limit - additional else { return budgetFailure(creating: creating) }

        var root: KittyImageData?
        if target.format != KittyResidentImage.Format.rgba.rawValue {
            guard let rgba = target.copyRGBA(using: allocator) else { return reject("ENOMEM: out of memory") }
            root = rgba
        }
        defer { if let root { free(root) } }

        guard let animation = target.animation ?? allocator.makeAnimation() else { return reject("ENOMEM: out of memory") }
        var ownsAnimation = target.animation == nil
        defer {
            if ownsAnimation {
                animation.pointee.frames.release(allocator: allocator)
                allocator.destroyAnimation(animation)
            }
        }
        var canvas: UnsafeMutablePointer<UInt8>?
        defer { if let canvas, bytes > 0 { allocator.releasePixels(canvas, bytes) } }
        if creating {
            guard let pixels = allocator.pixels(bytes) else { return reject("ENOMEM: out of memory") }
            canvas = pixels
            if command.create_frame == 0 {
                PixelCompositor.fill(pixels, count: bytes, color: command.background)
            } else {
                let base: UnsafePointer<UInt8>
                if command.create_frame == 1, let root {
                    base = root.pixels
                } else {
                    base = UnsafePointer(target.framePixels(command.create_frame)!)
                }
                UnsafeMutableRawPointer(pixels).copyMemory(from: base, byteCount: bytes)
            }
            compose(source, into: pixels, target: target)
            let minimum = animation.pointee.frames.count + 1
            guard animation.pointee.frames.reserve(minimum, exact: false, allocator: allocator) else {
                return reject("ENOMEM: out of memory")
            }
        }

        // Eviction can swap dense records. The target ID is protected, and all
        // fallible allocations complete before publishing its replacement pointers.
        guard store.reserve(replacing: oldSize, with: oldSize + additional, preserving: target.id) else { return budgetFailure(creating: creating) }
        let stored = store.resolve(target.id, number: 0)!
        if let converted = root {
            free(stored.pointee.data)
            stored.pointee.data = converted
            stored.pointee.format = KittyResidentImage.Format.rgba.rawValue
            stored.pointee.generation = store.markChanged()
            root = nil
        }
        if ownsAnimation {
            store.table.pointee.attach(animation, to: stored)
            ownsAnimation = false
        }
        if let pixels = canvas {
            let gap = command.gap_ms == 0 ? 40 : UInt32(clamping: command.gap_ms)
            animation.pointee.frames.append(.init(pixels: pixels, byte_count: bytes, gap_ms: gap))
            canvas = nil
            _ = store.markChanged()
        } else {
            compose(source, into: stored.pointee.framePixels(number)!, target: target)
            let frames = animation.pointee.frames
            let gaps = KittyFrameGaps(extra: .init(first: frames.entries, count: UInt32(frames.count)))
            let visible = animation.pointee.playback.edited(gaps, number: number, gap: command.gap_ms)
            let stamp = store.markChanged()
            if visible { stored.pointee.generation = stamp }
        }
    }

    private func compose(_ source: KittyResidentImage, into destination: UnsafeMutablePointer<UInt8>, target: KittyResidentImage) {
        PixelCompositor.compose(output: destination, input: source.data.pixels!, rect: .init(
            dst_stride: target.width, dst_height: target.height, dst_x: command.x, dst_y: command.y,
            src_stride: source.width, src_x: 0, src_y: 0, width: source.width, height: source.height
        ), overwrite: command.composition_mode == 1)
    }

    private func free(_ data: KittyImageData) {
        if data.byte_count > 0 {
            store.allocator.releasePixels(.init(mutating: data.pixels), Int(data.byte_count))
        }
    }

    private func budgetFailure(creating: Bool) {
        reject(creating ? "ENOSPC: animation frame storage full" : "ENOMEM: out of memory")
    }

    private func reject(_ message: StaticString) {
        upload.reject(message)
    }
}
