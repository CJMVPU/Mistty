// Both the PTY and the standalone replay enter here under exclusive access.
// The decoder owns the request. Only a copied, unfinished load may escape.
nonisolated extension ScreenResources {
    func executeImage(_ visit: UnsafeMutablePointer<KittyImageVisit>, geometry: TerminalGeometry) {
        guard budget.pointee.limit > 0 else { return }
        let store = imageStore
        var scratch = KittyPending()
        withUnsafeMutablePointer(to: &scratch) { pending in
            let transaction = KittyExecution(visit: visit, load: pending, screen: self, geometry: geometry, store: store)
            transaction.execute()
        }
        scratch.discard(store.allocator)
    }

    var imageStore: KittyImageStore {
        .init(table: images.images, budget: budget, generation: images.generation, dirty: images.dirty,
              loading: loading, next_image_id: next_image_id,
              completion_peak: completion_peak, placements: images)
    }
}

nonisolated extension KittyImageStore {
    func cancelUpload() {
        guard let pending = loading.pointee else { return }
        loading.pointee = nil
        pending.pointee.discard(allocator)
        allocator.release(pending, MemoryLayout<KittyPending>.stride)
    }

    func clearImages() {
        cancelUpload()
        placements.destroy(allocator: allocator)
        budget.pointee.reserved = 0
        next_image_id.pointee = UInt32.max / 2
        completion_peak.pointee = 0
        placements.next_internal.pointee = 0
        generation.pointee = 0
        dirty.pointee = true
    }

    func setLimit(_ limit: UInt64) {
        if limit == 0 {
            clearImages()
            markChanged()
        } else if limit < budget.pointee.reserved {
            _ = evict(bytes: budget.pointee.reserved - limit, preserving: nil)
        }
        budget.pointee.limit = limit
    }
}

private nonisolated extension KittyPending {
    mutating func discard(_ allocator: KittyImageAllocator) {
        if let bytes = payload.bytes { allocator.releasePixels(bytes, payload.capacity) }
        image.releasePixels(using: allocator)
    }
}

nonisolated struct KittyExecution {
    let visit: UnsafeMutablePointer<KittyImageVisit>
    let load: UnsafeMutablePointer<KittyPending>
    let screen: ScreenResources
    let geometry: TerminalGeometry
    let store: KittyImageStore

    var pending: UnsafeMutablePointer<KittyPending>? { screen.loading.pointee }
    private var cell: KittyExtent {
        .init(width: geometry.width_px / UInt32(geometry.cols), height: geometry.height_px / UInt32(geometry.rows))
    }

    func execute() {
        let request = visit.pointee.request
        let parameters = visit.pointee.parameters
        visit.pointee.reply.id = request.image
        visit.pointee.reply.image_number = request.number
        var quiet = request.quiet
        defer {
            let reply = visit.pointee.reply
            visit.pointee.send = quiet == 0 ? (reply.id != 0 || reply.image_number != 0)
                : quiet == 1 && visit.pointee.error.count != 0
        }
        if request.image != 0 && request.number != 0 {
            return reject("EINVAL: image ID and number are mutually exclusive")
        }
        switch request.action {
        case UInt8(ascii: "q"):
            guard request.image != 0 else {
                visit.pointee.reply = .init()
                return reject("EINVAL: image ID required")
            }
            if begin(parameters.transmission) { _ = complete() }
        case UInt8(ascii: "t"), UInt8(ascii: "T"), UInt8(ascii: "f"):
            if let pending {
                if quiet == 0 {
                    quiet = pending.pointee.quiet
                } else {
                    pending.pointee.quiet = quiet
                }
            }
            if pending?.pointee.has_frame ?? (request.action == UInt8(ascii: "f")) {
                KittyFrameTransaction(command: pending?.pointee.frame ?? parameters.frame, upload: self).run()
            } else {
                transmit()
            }
        case UInt8(ascii: "p"): display(parameters.display)
        case UInt8(ascii: "d"):
            store.cancelUpload()
            delete(parameters.deletion)
            visit.pointee.reply = .init()
        case UInt8(ascii: "a"): reply(KittyAnimationCommands(store: store).control(parameters.control))
        case UInt8(ascii: "c"): reply(KittyAnimationCommands(store: store).compose(parameters.composition))
        default: visit.pointee.reply = .init()
        }
    }

    func reject(_ message: StaticString) {
        visit.pointee.error = .init(bytes: message.utf8Start, count: message.utf8CodeUnitCount)
    }

    private func reply(_ frame: KittyFrameReply) {
        visit.pointee.reply = frame.fields
        visit.pointee.error = .init(bytes: frame.error_bytes, count: frame.error_count)
    }

    private func transmit() {
        let request = visit.pointee.request
        if let pending {
            guard append(to: pending) else { return }
            if request.more { visit.pointee.reply = .init(); return }
            take(pending)
        } else {
            if request.image != 0 {
                var removal = KittyDeleteCommand()
                removal.kind = UInt8(ascii: "i")
                removal.image_id = request.image
                removal.delete_images = true
                delete(removal)
            }
            if request.action == UInt8(ascii: "T") {
                let parameters = visit.pointee.parameters.transmit_display
                guard begin(parameters.transmission) else { return }
                load.pointee.has_display = true
                load.pointee.display = parameters.display
            } else {
                guard begin(visit.pointee.parameters.transmission) else { return }
            }
        }
        if load.pointee.image.id == 0 {
            let implicit = load.pointee.image.number == 0
            let table = store.table.pointee
            load.pointee.image.id = Self.nextImageID(cursor: &screen.next_image_id.pointee, implicit: implicit, count: table.count) {
                table.occupied(from: $0, count: $1)
            }
            if implicit { load.pointee.image.metadata |= 2 }
        }
        if request.more { hold(); return }
        guard complete() else { return }
        let image = load.pointee.image
        guard store.publish(image) else { return reject("ENOMEM: out of memory") }
        // Storage now owns the pixels even if a deferred placement fails.
        load.pointee.image = .init()
        visit.pointee.reply.id = image.id
        if load.pointee.has_display {
            var placement = load.pointee.display
            placement.image_id = image.id
            display(placement)
            visit.pointee.reply.id = image.id
        }
        if image.metadata & 2 != 0 {
            visit.pointee.reply = .init()
            visit.pointee.error = .init()
        }
    }

    /// Numbered transmissions receive the lowest free positive ID. Anonymous
    /// transmissions advance the screen's wrapping cursor even if a later step fails.
    static func nextImageID(
        cursor: inout UInt32, implicit: Bool, count: Int,
        occupied: (UInt32, Int) -> Int
    ) -> UInt32 {
        var candidate: UInt32 = implicit ? cursor : 1
        // An empty map needs no membership checks. The two extra positions cover zero and the first vacancy.
        var remaining = count == 0 ? 0 : count + 2
        while remaining > 0 {
            if candidate == 0 {
                candidate = 1
                remaining -= 1
                continue
            }
            let span = min(remaining, Int(UInt32.max) - Int(candidate) + 1)
            let taken = occupied(candidate, span)
            candidate &+= UInt32(truncatingIfNeeded: taken)
            if taken < span { break }
            remaining -= taken
        }
        if candidate == 0 { candidate = 1 }
        if implicit { cursor = candidate &+ 1 }
        return candidate
    }
}

nonisolated extension KittyExecution {
    func begin(_ input: KittyTransmission) -> Bool {
        if input.format_unknown { reject("EINVAL: unsupported format"); return false }
        load.pointee.quiet = visit.pointee.request.quiet
        load.pointee.reply = .init(id: input.image_id, image_number: input.image_number, placement_id: input.placement_id, frame: 0)
        load.pointee.image = .init(id: input.image_id, number: input.image_number, width: input.width, height: input.height,
            format: input.format, compression: input.compression, metadata: input.usage & 1, data: .init(),
            generation: 0, transmission: 0, animation: nil)
        if input.medium == 0 { return appendBytes(to: load) }
        let payload = visit.pointee.payload
        let source = KittyImageSource(command: input, buffer: buffer(load))
        let status = source.read(.init(start: payload.bytes, count: payload.count), policy: screen.image_policy.pointee)
        if let message = status.message { reject(message); return false }
        return true
    }

    private func buffer(_ target: UnsafeMutablePointer<KittyPending>) -> KittyImageBuffer {
        .init(state: target.pointer(to: \.payload)!, allocator: store.allocator)
    }

    private func appendBytes(to target: UnsafeMutablePointer<KittyPending>) -> Bool {
        let payload = visit.pointee.payload
        let input = UnsafeBufferPointer(start: payload.bytes, count: payload.count)
        switch buffer(target).append(input, final: !visit.pointee.request.more) {
        case KittyImageResult.ok: return true
        case KittyImageResult.outOfMemory: reject("ENOMEM: out of memory")
        default: reject("EINVAL: invalid data")
        }
        return false
    }

    func append(to pending: UnsafeMutablePointer<KittyPending>) -> Bool {
        visit.pointee.reply = pending.pointee.reply
        return appendBytes(to: pending)
    }

    func hold() {
        let size = MemoryLayout<KittyPending>.stride
        guard let memory = store.allocator.allocate(size) else { return reject("ENOMEM: out of memory") }
        let pending = memory.bindMemory(to: KittyPending.self, capacity: 1)
        pending.initialize(to: load.pointee)
        load.pointee = .init()
        screen.loading.pointee = pending
        visit.pointee.reply = .init()
    }

    func take(_ pending: UnsafeMutablePointer<KittyPending>) {
        screen.loading.pointee = nil
        load.pointee = pending.move()
        store.allocator.release(pending, MemoryLayout<KittyPending>.stride)
    }

    func complete() -> Bool {
        let bytes = buffer(load)
        let frame = load.pointee.has_frame
        let result = bytes.finish(&load.pointee.image, frame: frame, peak: &screen.completion_peak.pointee)
        if let message = result.message { reject(message); return false }
        return true
    }

    private func display(_ command: KittyDisplay) {
        let cursor = screen.scroll.cursor.pointee
        let region = geometry.scrolling_region
        let state = KittyDisplayState(page_pin: UnsafeRawPointer(cursor.page_pin!).assumingMemoryBound(to: TrackedPinSlot.self),
            pin_context: UnsafeMutableRawPointer(mutating: screen.page_allocator), cell: cell,
            screen: .init(cols: UInt32(geometry.cols), rows: UInt32(geometry.rows)),
            margins: .init(top: UInt32(region.top), bottom: UInt32(region.bottom), left: UInt32(region.left), right: UInt32(region.right)),
            cursor: .init(x: UInt32(cursor.x), y: UInt32(cursor.y)))
        let result = command.place(in: state, store: store)
        visit.pointee.reply = result.fields
        visit.pointee.error = .init(bytes: result.error_bytes, count: result.error_count)
        visit.pointee.move_cursor = result.move_cursor
        visit.pointee.move = result.move
        visit.pointee.pin_failed = result.pin_failed
    }

    private func delete(_ command: KittyDeleteCommand) {
        let pages = screen.scroll.history.grid.pointee
        let cursor = screen.scroll.cursor.pointee
        withUnsafePointer(to: store) { images in
            let access = KittyDeleteAccess(images: images, tail: pages.pages.last, cell: cell,
                dimensions: screen.scroll.access.pointee.dimensions, rows: pages.rows, columns: pages.cols,
                terminal_columns: geometry.cols, cursor_x: cursor.x, cursor_y: cursor.y)
            var deletion = KittyDeletion(command: command, access: access, warning: KittyDeletion.warning(for: command))
            deletion.execute()
            visit.pointee.warning = deletion.warning.rawValue
            if deletion.changed { _ = store.markChanged() }
        }
    }
}
