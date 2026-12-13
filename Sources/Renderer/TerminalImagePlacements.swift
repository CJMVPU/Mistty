import Darwin

/// Produces a viewport rebuild's ordered placement inputs from the screen's
/// borrowed tables. The page list translates tracked pins to screen coordinates.
nonisolated enum TerminalImagePlacements {
    static func prune(_ cache: RenderImageSlots, using images: KittyResidentImages) {
        for slot in 0..<cache.capacity where cache.occupied[slot] & 0x80 != 0 {
            let index = images.index(of: cache.keys[slot])
            if index < 0 || images.records[index].data.pixels == nil {
                cache.entries[slot].image.unloading = true
            }
        }
    }

    static func anchors(
        in table: KittyPlacementTable, images: KittyResidentImages, cursor: inout Int, virtual: inout Bool,
        output: UnsafeMutableBufferPointer<RenderImageAnchor>
    ) -> Int {
        var written = 0
        while cursor < table.capacity && written < output.count {
            let index = cursor
            cursor += 1
            guard table.slots[index] & 0x80 != 0 else { continue }
            let value = table.values.advanced(by: index)
            var root = index, key = table.keys[index], offset = KittyPlacementOffset()
            let location = value.pointee.location
            if location.kind == PlacementABI.virtual {
                virtual = true
                continue
            }
            if location.kind == PlacementABI.relative {
                let edge = location.payload.relative
                key = edge.parent
                offset = .init(horizontal: edge.horizontal_offset, vertical: edge.vertical_offset)
                root = table.root(&key, offset: &offset)
                guard root >= 0 else { continue }
            }
            let anchor = table.values[root].location
            let deferred = anchor.kind == PlacementABI.virtual
            if deferred { virtual = true }
            let image = images.index(of: table.keys[index].image)
            guard image >= 0, images.records[image].data.pixels != nil else { continue }
            output[written] = .init(image: images.records.advanced(by: image), placement: value,
                                    pin: deferred ? nil : anchor.payload.pin, root: key,
                                    x: Int64(offset.horizontal), y: Int64(offset.vertical))
            written += 1
        }
        return written
    }

    private static func placement(
        _ layout: KittyPlacementLayout, image: UInt32, x: Int64, y: Int64, z: Int32
    ) -> RenderCapturePlacement {
        .init(image_id: image, x: Int32(x), y: Int32(y), z: z, width: layout.pixels.width, height: layout.pixels.height,
              cell_offset_x: layout.offset.x, cell_offset_y: layout.offset.y, source_x: layout.source.x,
              source_y: layout.source.y, source_width: layout.source.width, source_height: layout.source.height)
    }

    static func project(
        _ anchors: UnsafeBufferPointer<RenderImageAnchor>, cell: KittyExtent, viewport: KittyViewport,
        cache: inout RenderImageSlots, into placements: inout RenderPlacements, failed: inout Bool
    ) {
        for anchor in anchors {
            let image = anchor.image.pointee, source = anchor.placement.pointee
            let layout = KittyPlacementGeometry.layout(source.sizing, image: .init(width: image.width, height: image.height), cell: cell)
            let position = KittyViewport(x: anchor.x, y: anchor.y, columns: viewport.columns, rows: viewport.rows)
            guard KittyPlacementGeometry.visible(layout.grid, in: position) else { continue }
            guard cache.prepare(image) else { failed = true; continue }
            guard layout.pixels.width != 0 && layout.pixels.height != 0 else { continue }
            if !placements.append(placement(layout, image: image.id, x: anchor.x, y: anchor.y, z: source.z)) { failed = true }
        }
    }

    /// A placeholder can still anchor a relative image when its own pixels are
    /// pending or its fragment is empty. Resolve that key and its pixels together.
    static func placeholder(
        in table: KittyPlacementTable, images: KittyResidentImages, span: inout RenderPlaceholder,
        into output: inout RenderCapturePlacement, found: inout Bool
    ) -> UnsafePointer<KittyResidentImage>? {
        let slot = table.placeholder(&span.key)
        found = slot >= 0
        guard found else { return nil }
        let index = images.index(of: span.key.image)
        guard index >= 0 else { return nil }
        let image = images.records.advanced(by: index)
        guard image.pointee.data.pixels != nil else { return nil }
        let source = table.values[slot]
        let grid = KittyCellGrid(cols: source.columns, rows: source.rows)
        guard let layout = KittyPlacementGeometry.virtual(grid, fragment: span.fragment,
                  image: .init(width: image.pointee.width, height: image.pointee.height), cell: span.cell),
              layout.pixels.width > 0, layout.pixels.height > 0 else { return nil }
        output = placement(layout, image: span.key.image, x: Int64(span.x), y: Int64(span.y), z: -1)
        return UnsafePointer(image)
    }

    static func order(_ items: UnsafeMutableBufferPointer<RenderCapturePlacement>) -> RenderLayerEnds {
        // Overlapping pieces with equal z and image ID rely on this exact partition order.
        PatternDefeatingSort(elements: items, precedes: { lhs, rhs in
            lhs.z < rhs.z || (lhs.z == rhs.z && lhs.image_id < rhs.image_id)
        }).sort()
        func end(before layer: Int32, startingAt first: Int) -> Int {
            var low = first, high = items.count
            while low < high {
                let mid = low + (high - low) / 2
                if items[mid].z < layer { low = mid + 1 } else { high = mid }
            }
            return low
        }
        let background = end(before: Int32.min / 2, startingAt: 0)
        return .init(background: UInt32(background), text: UInt32(end(before: 0, startingAt: background)))
    }
}

/// The live renderer and each synchronized-output snapshot own separate placement records.
nonisolated extension RenderPlacements {
    private mutating func reserve(_ needed: Int, allocate: (Int) -> UnsafeMutableRawPointer?) -> Bool {
        if needed <= capacity { return true }
        let next = max(needed, max(8, capacity + capacity / 2))
        let (bytes, overflow) = next.multipliedReportingOverflow(by: MemoryLayout<RenderCapturePlacement>.stride)
        guard !overflow, let replacement = allocate(bytes)?.bindMemory(to: RenderCapturePlacement.self, capacity: next) else { return false }
        if count > 0 { replacement.initialize(from: items, count: count) }
        free(items)
        items = replacement
        capacity = next
        return true
    }

    mutating func append(_ placement: RenderCapturePlacement, allocate: (Int) -> UnsafeMutableRawPointer? = { malloc($0) }) -> Bool {
        guard reserve(count + 1, allocate: allocate) else { return false }
        items[count] = placement
        count += 1
        return true
    }

    mutating func copy(from source: RenderPlacements, allocate: (Int) -> UnsafeMutableRawPointer? = { malloc($0) }) -> Bool {
        guard reserve(source.count, allocate: allocate) else { return false }
        if source.count > 0 { items.update(from: source.items, count: source.count) }
        count = source.count
        below_background = source.below_background
        below_text = source.below_text
        return true
    }

    mutating func finish() {
        let layers = TerminalImagePlacements.order(.init(start: items, count: count))
        below_background = layers.background
        below_text = layers.text
    }

    mutating func release() {
        free(items)
        self = .init()
    }
}
