private nonisolated extension KittyFrameReply {
    init(_ fields: KittyReplyFields, error: StaticString? = nil) {
        self.init(fields: fields, error_bytes: error?.utf8Start, error_count: error?.utf8CodeUnitCount ?? 0)
    }
}

/// Storage lends pixels only after validation and any fallible RGBA conversion.
nonisolated struct KittyAnimationCommands {
    let store: KittyImageStore

    private func withImage(
        _ id: UInt32, number: UInt32, placement: UInt32,
        _ body: (KittyReplyFields, UnsafeMutablePointer<KittyResidentImage>) -> KittyFrameReply
    ) -> KittyFrameReply {
        let fields = KittyReplyFields(id: id, image_number: number, placement_id: placement, frame: 0)
        guard id != 0 || number != 0 else { return .init(fields, error: "EINVAL: image ID or number required") }
        guard let image = store.resolve(id, number: number) else { return .init(fields, error: "ENOENT: image not found") }
        return body(fields, image)
    }

    func control(_ command: KittyFrameControl) -> KittyFrameReply {
        withImage(command.image_id, number: command.image_number, placement: command.placement_id) { fields, image in
            if image.pointee.animation == nil, let created = store.allocator.makeAnimation() {
                store.table.pointee.attach(created, to: image)
            }
            guard let animation = image.pointee.animation else { return .init(fields, error: "ENOMEM: out of memory") }
            let frames = animation.pointee.frames
            let gaps = KittyFrameGaps(extra: .init(first: frames.entries, count: UInt32(frames.count)))
            animation.pointee.playback.control(gaps, command) { changed in
                let stamp = store.markChanged()
                if changed { image.pointee.generation = stamp }
            }
            return .init()
        }
    }

    func compose(_ command: KittyFrameComposition) -> KittyFrameReply {
        withImage(command.image_id, number: command.image_number, placement: command.placement_id) { fields, original in
            let image = original.pointee
            var reply = fields
            reply.id = image.id
            guard image.data.pixels != nil else { return .init(reply, error: "EINVAL: image data incomplete") }
            let source = command.source_frame, destination = command.dest_frame
            guard source > 0 && source <= image.frameCount else { return .init(reply, error: "ENOENT: source frame not found") }
            guard destination > 0 && destination <= image.frameCount else { return .init(reply, error: "ENOENT: destination frame not found") }
            let width = command.width == 0 ? image.width : command.width
            let height = command.height == 0 ? image.height : command.height
            // Widen before addition. Both endpoint checks use the full protocol range.
            let dx = UInt64(command.x), dy = UInt64(command.y)
            let sx = UInt64(command.left_edge), sy = UInt64(command.top_edge)
            guard dx + UInt64(width) <= image.width && dy + UInt64(height) <= image.height else {
                return .init(reply, error: "EINVAL: destination rectangle out of bounds")
            }
            guard sx + UInt64(width) <= image.width && sy + UInt64(height) <= image.height else {
                return .init(reply, error: "EINVAL: source rectangle out of bounds")
            }
            if source == destination, max(sx, dx) < min(sx, dx) + UInt64(width), max(sy, dy) < min(sy, dy) + UInt64(height) {
                return .init(reply, error: "EINVAL: source and destination rectangles overlap")
            }
            guard let stored = store.convertToRGBA(original), let output = stored.pointee.framePixels(destination),
                  let input = stored.pointee.framePixels(source) else { return .init(reply, error: "ENOMEM: out of memory") }
            let rect = KittyBlitRect(dst_stride: image.width, dst_height: image.height, dst_x: command.x, dst_y: command.y,
                                     src_stride: image.width, src_x: command.left_edge, src_y: command.top_edge, width: width, height: height)
            PixelCompositor.compose(output: output, input: input, rect: rect, overwrite: command.composition_mode != 0)
            let stamp = store.markChanged()
            if destination - 1 == (stored.pointee.animation?.pointee.playback.current_index ?? 0) { stored.pointee.generation = stamp }
            return .init(reply)
        }
    }
}
