#if !MISTTY_REPLAY
import Metal
#endif
/// A plane owns its placements and pixels. Only a live plane can own Metal textures.
nonisolated final class TerminalImagePlane {
    private struct Geometry: Equatable {
        let viewport: ScreenIdentity.Position
        let alternate: Bool
        let generation: UInt64
        let columns, rows: UInt16
        let width, height, cellWidth, cellHeight: UInt32
        let content: ScreenIdentity.Content?

        init(_ read: SurfaceTextRead, start: PagePosition, size: TerminalGeometry, cell: KittyExtent, virtual: Bool) {
            viewport = .init(start)
            alternate = read.view.alternate
            generation = read.view.screen_generation
            columns = size.cols
            rows = size.rows
            width = size.width_px
            height = size.height_px
            cellWidth = cell.width
            cellHeight = cell.height
            content = virtual ? .init(read) : nil
        }
    }

    private struct Key: Hashable {
        let image: UInt32
        let reference: UInt64

        init(_ key: KittyPlacementKey) {
            image = key.image
            reference = key.reference
        }
    }

    private var geometry: Geometry?
    private var virtual = false
    private(set) var slots = RenderImageSlots()
    private(set) var placements = RenderPlacements()
    private(set) var revision: UInt64 = 1
    private(set) var uploadRevision: UInt64 = 0
    private var needsUpload = true

    deinit {
        slots.release()
        placements.release()
    }

    var items: UnsafeBufferPointer<RenderCapturePlacement> {
        .init(start: placements.items, count: placements.count)
    }

    #if !MISTTY_REPLAY
    func upload(device: any MTLDevice) {
        guard needsUpload else { return }
        uploadRevision &+= 1
        needsUpload = !slots.upload(device: device)
    }
    #endif

    func snapshot() -> TerminalImagePlane? {
        let result = TerminalImagePlane()
        guard result.placements.copy(from: placements) else { return nil }
        let visible = items
        guard slots.count == 0 || TerminalImageCapture.capture(visible, from: &slots, into: &result.slots) else { return nil }
        result.virtual = virtual
        return result
    }

    func adopt(_ incoming: TerminalImagePlane) {
        TerminalImageCapture.adopt(live: slots, incoming: incoming.slots)
        swap(&slots, &incoming.slots)
        swap(&placements, &incoming.placements)
        virtual = incoming.virtual
        revision &+= 1
        needsUpload = true
        geometry = nil
    }

    /// The live view and capture cache are independent consumers of the same dirty bit.
    func rebuild(_ grid: TerminalGrid, cell: KittyExtent, capture: Bool = false) {
        let storage = grid.activeStorage.images
        let table = storage.table.pointee, images = storage.images.pointee
        let forced = capture || storage.dirty.pointee
        if !forced && !virtual && placements.count == 0 && table.count == 0 { return }
        let read = SurfaceTextRead(view: grid.textView())
        let start = read.viewport, size = grid.geometry.pointee
        if !forced && geometry == Geometry(read, start: start, size: size, cell: cell, virtual: virtual) { return }
        var failed = false
        defer {
            geometry = Geometry(read, start: start, size: size, cell: cell, virtual: virtual)
            storage.dirty.pointee = capture || failed
        }
        revision &+= 1
        needsUpload = true
        placements.count = 0
        placements.below_background = 0
        placements.below_text = 0
        virtual = false
        if slots.count != 0 { TerminalImagePlacements.prune(slots, using: images) }
        guard table.count != 0 else { return }

        let pages = read.view.grid.pointee, dimensions = read.view.pages.reader.pointee.dimensions
        let top = start.absoluteRow(last: pages.pages.last!, total: pages.total_rows, dimensions: dimensions)
        let pixelCell = KittyExtent(width: size.width_px / UInt32(size.cols), height: size.height_px / UInt32(size.rows))
        let viewport = KittyViewport(x: 0, y: 0, columns: Int64(size.cols), rows: Int64(size.rows))
        var deferred: [RenderImageAnchor] = []
        withUnsafeTemporaryAllocation(of: RenderImageAnchor.self, capacity: 32) { batch in
            var cursor = 0
            while cursor < table.capacity {
                let count = TerminalImagePlacements.anchors(in: table, images: images, cursor: &cursor, virtual: &virtual, output: batch)
                var anchored = 0
                for var entry in batch.prefix(count) {
                    guard let pin = entry.pin?.pointee.coordinates else { deferred.append(entry); continue }
                    if pin.garbage { continue }
                    entry.x += Int64(pin.x)
                    entry.y += Int64(pin.absoluteRow(last: pages.pages.last!, total: pages.total_rows, dimensions: dimensions) - top)
                    batch[anchored] = entry
                    anchored += 1
                }
                TerminalImagePlacements.project(.init(start: batch.baseAddress, count: anchored), cell: pixelCell, viewport: viewport,
                                                cache: &slots, into: &placements, failed: &failed)
            }
        }
        if virtual {
            var origins: [Key: (x: Int64, y: Int64)] = [:]
            grid.visiblePlaceholders(start: start) { run, row in
                var span = RenderPlaceholder(key: .init(reference: UInt64(run.placement), image: run.image),
                    fragment: .init(x: run.col, y: run.row, width: run.width, height: 1),
                    cell: cell, x: Int32(run.column), y: Int32(row))
                var found = false, draw = RenderCapturePlacement()
                if let image = TerminalImagePlacements.placeholder(in: table, images: images, span: &span, into: &draw, found: &found) {
                    if !slots.prepare(image.pointee) || !placements.append(draw) { failed = true }
                }
                guard found && !deferred.isEmpty else { return }
                let key = Key(span.key), old = origins[key]
                origins[key] = (min(old?.x ?? .max, Int64(run.column)), min(old?.y ?? .max, Int64(row)))
            }
            var used = 0
            for var entry in deferred {
                guard let origin = origins[Key(entry.root)] else { continue }
                entry.x += origin.x
                entry.y += origin.y
                deferred[used] = entry
                used += 1
            }
            deferred.withUnsafeBufferPointer { buffer in
                TerminalImagePlacements.project(.init(rebasing: buffer.prefix(used)), cell: pixelCell, viewport: viewport,
                                                cache: &slots, into: &placements, failed: &failed)
            }
        }
        placements.finish()
    }
}
