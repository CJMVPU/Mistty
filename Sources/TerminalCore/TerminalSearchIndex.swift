/// The serial search queue owns this index. Grid access is confined to
/// refresh, capture and navigation. Page keys in the cache are never followed.
nonisolated final class TerminalSearchIndex {
    typealias Hit = TerminalPageMatcher.Hit

    private struct Key: Hashable {
        let address: UInt
        let serial: UInt64
        let rows: UInt16

        init(_ node: PageChain.Page, dimensions: Int) {
            address = UInt(bitPattern: node)
            serial = node.pointee.serial
            rows = UInt16(PageDimensions(node, offset: dimensions).rows)
        }
    }

    private struct Entry {
        let hits: [Hit]
        let overlap: Int
    }

    private struct Page {
        let key: Key
        let node: PageChain.Page
        let first: Int
        var hitEnd = 0
        var result: Entry?
        var rows: Range<Int> { first..<(first + Int(key.rows)) }
    }

    private struct Location {
        let page: Int
        let hit: Hit
        var end: Int { page + hit.span }
    }

    private struct Screen {
        var generation: UInt64 = 0
        var columns: UInt16 = 0
        var height: UInt16 = 0
        var history = [Key: Entry]()
        var selection = TrackedSelection()
    }

    private let matcher: TerminalPageMatcher
    private var screens = [Screen(), Screen()]
    private var screen = 0
    private var pages = [Page]()
    private var visible = 0..<0
    private var active = 0
    private var topology: UInt64 = 0
    private var visiblePage = 0
    private var serial: UInt64 = 0
    private var pending = [Int]()
    private var overlap = 0
    private var current: Location?
    private(set) var total = 0
    private(set) var selected: Int?
    private(set) var needsPaint = true

    init?(query: UnsafeBufferPointer<UInt8>) {
        guard let matcher = TerminalPageMatcher(query: query) else { return nil }
        self.matcher = matcher
    }

    var complete: Bool { pending.isEmpty }

    func close(_ grid: TerminalGrid) {
        clearSelection(0, on: grid.primaryStorage)
        if screens[1].generation == UInt64(grid.screens.pointee.alternate_generation),
           let alternate = grid.alternateFields {
            clearSelection(1, on: alternate)
        }
    }

    private func clearSelection(_ index: Int, on fields: ScreenResources) {
        let store = fields.scroll.history.grid.pointer(to: \.tracked_pins)!
        screens[index].selection.replace(with: .init(), in: store)
    }

    func refresh(_ grid: TerminalGrid) {
        let view = grid.textView()
        let state = view.grid.pointee
        let dimensions = view.pages.reader.pointee.dimensions
        let anchor = state.viewport_pin!.pointer(to: \.coordinates)!
        let viewport = ScreenViewport(chain: state.pages, anchor: anchor, reader: nil, dimensions: dimensions,
                                      total: state.total_rows, height: Int(state.rows), offset: state.viewport_pin_row_offset.value,
                                      mode: state.viewport, cached: state.viewport_pin_row_offset.valid)
        screen = view.alternate ? 1 : 0
        if screens[screen].generation != view.screen_generation {
            // Destroying an alternate screen also destroys its pin slab.
            screens[screen] = Screen(generation: view.screen_generation)
        }
        if screens[screen].columns != state.cols || screens[screen].height != state.rows {
            screens[screen].history.removeAll()
            screens[screen].columns = state.cols
            screens[screen].height = state.rows
        }
        serial = state.page_serial
        topology = state.pages.topology
        visiblePage = 0
        let top = viewport.current
        let bottom = viewport.active
        var row = 0
        var node = state.pages.first
        pages.removeAll(keepingCapacity: true)
        while let page = node {
            if page == top.node {
                visiblePage = pages.count
                let start = row + Int(top.y)
                visible = start..<(start + Int(state.rows))
            }
            if page == bottom.node { active = pages.count }
            let key = Key(page, dimensions: dimensions)
            pages.append(Page(key: key, node: page, first: row))
            row += Int(key.rows)
            node = page.pointee.next
        }
        schedule()
        if complete { indexHits() }
        restoreSelection(view)
        needsPaint = true
    }

    private func schedule() {
        total = 0
        overlap = 0
        pending.removeAll(keepingCapacity: true)
        var retained = [Key: Entry]()
        var priority = [Int]()
        // Only immutable history can be reused. Invalidate a boundary page
        // when any page contributing to its lookahead is mutable or gone.
        for index in pages.indices {
            let key = pages[index].key
            if let cached = screens[screen].history[key], index + cached.overlap < active,
               (0...cached.overlap).allSatisfy({ screens[screen].history[pages[index + $0].key] != nil }) {
                pages[index].result = cached
                retained[key] = cached
                total += cached.hits.count
                overlap = max(overlap, cached.overlap)
            } else if pages[index].rows.overlaps(visible) {
                priority.append(index)
            } else {
                pending.append(index)
            }
        }
        screens[screen].history = retained
        pending.append(contentsOf: priority)
    }

    func isCurrent(_ grid: TerminalGrid) -> Bool {
        let view = grid.textView()
        return view.alternate == (screen == 1) && view.screen_generation == screens[screen].generation &&
            view.grid.pointee.page_serial == serial && view.grid.pointee.cols == screens[screen].columns &&
            view.grid.pointee.rows == screens[screen].height
    }

    private func livePage(_ index: Int, view: SurfaceTextView) -> PageChain.Page? {
        guard view.alternate == (screen == 1), view.screen_generation == screens[screen].generation,
              view.grid.pointee.cols == screens[screen].columns, view.grid.pointee.rows == screens[screen].height else { return nil }
        let chain = view.grid.pointee.pages
        // Under the grid lock, only follow a borrowed node if the chain still
        // owns every link from refresh. A changed chain requires a fresh walk.
        if topology != 0 && chain.topology == topology {
            let node = pages[index].node
            return Key(node, dimensions: view.pages.reader.pointee.dimensions) == pages[index].key ? node : nil
        }
        var node: PageChain.Page?
        if index < pages.count / 2 {
            node = chain.first
            for _ in 0..<index { node = node?.pointee.next }
        } else {
            node = chain.last
            for _ in (index + 1)..<pages.count { node = node?.pointee.prev }
        }
        guard let node, Key(node, dimensions: view.pages.reader.pointee.dimensions) == pages[index].key else { return nil }
        return node
    }

    /// A page can be pruned between steps. In that case discard the pending
    /// work and let the coalesced output notification schedule a fresh scan.
    func capture(_ grid: TerminalGrid) -> Int? {
        guard let index = pending.last else { return nil }
        let view = grid.textView()
        guard let node = livePage(index, view: view), let extra = matcher.capture(node, in: view),
              index + extra < pages.count else { return nil }
        var next = node.pointee.next
        for offset in 0..<extra {
            guard let page = next, Key(page, dimensions: view.pages.reader.pointee.dimensions) == pages[index + offset + 1].key else { return nil }
            next = page.pointee.next
        }
        return extra
    }

    func scan(overlap extra: Int) {
        let index = pending.removeLast()
        let entry = Entry(hits: matcher.matches(), overlap: extra)
        pages[index].result = entry
        if index + extra < active { screens[screen].history[pages[index].key] = entry }
        total += entry.hits.count
        overlap = max(overlap, extra)
        if pages[index].first < visible.upperBound && pages[index + extra].rows.upperBound > visible.lowerBound {
            needsPaint = true
        }
        if complete { indexHits() }
        if let current, current.page < index { selected = (selected ?? 0) + entry.hits.count }
    }

    private func indexHits() {
        var count = 0
        for index in pages.indices {
            count += pages[index].result?.hits.count ?? 0
            pages[index].hitEnd = count
        }
    }

    private func visibleMatch(_ location: Location) -> Bool {
        pages[location.page].first + Int(location.hit.firstY) < visible.upperBound &&
            pages[location.end].first + Int(location.hit.lastY) >= visible.lowerBound
    }

    private func chunks(_ location: Location, into result: inout [SearchPaintChunk]) {
        let hit = location.hit
        for index in location.page...location.end {
            let key = pages[index].key
            result.append(.init(node: key.address, serial: key.serial,
                                start: index == location.page ? hit.firstY : 0,
                                end: index == location.end ? hit.lastY + 1 : key.rows,
                                left: hit.firstX, right: hit.lastX, last: index == location.end))
        }
    }

    func paint() -> (matches: [SearchPaintChunk], selected: [SearchPaintChunk]) {
        var matches = [SearchPaintChunk]()
        var selection = [SearchPaintChunk]()
        if !pages.isEmpty {
            for index in max(0, visiblePage - overlap)..<pages.count {
                guard pages[index].first < visible.upperBound else { break }
                for hit in pages[index].result?.hits ?? [] {
                    let location = Location(page: index, hit: hit)
                    if visibleMatch(location) { chunks(location, into: &matches) }
                }
            }
        }
        if let current { chunks(current, into: &selection) }
        needsPaint = false
        return (matches, selection)
    }

    private func restoreSelection(_ view: SurfaceTextView) {
        current = nil
        selected = nil
        let selection = screens[screen].selection
        guard let first = selection.start, let last = selection.end else { return }
        let store = view.grid.pointer(to: \.tracked_pins)!
        guard TrackedPins.contains(store, first), TrackedPins.contains(store, last),
              !first.pointee.garbage, !last.pointee.garbage else {
            screens[screen].selection.replace(with: .init(), in: store)
            return
        }
        var offset = 0
        for index in pages.indices.reversed() {
            let hits = pages[index].result?.hits ?? []
            if pages[index].key.address == UInt(bitPattern: first.pointee.node) {
                for hit in hits.reversed() {
                    if hit.firstX == first.pointee.x && hit.firstY == first.pointee.y &&
                        pages[index + hit.span].key.address == UInt(bitPattern: last.pointee.node) &&
                        hit.lastX == last.pointee.x && hit.lastY == last.pointee.y {
                        current = Location(page: index, hit: hit)
                        selected = offset
                        return
                    }
                    offset += 1
                }
                break
            }
            offset += hits.count
        }
        if complete { screens[screen].selection.replace(with: .init(), in: store) }
    }

    func finish(_ grid: TerminalGrid) {
        let view = grid.textView()
        guard view.alternate == (screen == 1), view.screen_generation == screens[screen].generation else { return }
        restoreSelection(view)
        needsPaint = true
    }

    func navigate(_ direction: Int8, grid: TerminalGrid) -> Bool {
        let view = grid.textView()
        guard complete, total > 0 else { return false }
        let target: Int
        switch direction {
        case 1: target = ((selected ?? -1) + 1) % total
        case -1: target = ((selected ?? 0) + total - 1) % total
        default:
            guard let selected, selected < total else { return false }
            target = selected
        }
        // Results are numbered newest first. Search cumulative counts in page order.
        let ordinal = total - target - 1
        var low = 0, high = pages.count
        while low < high {
            let mid = (low + high) / 2
            if pages[mid].hitEnd <= ordinal { low = mid + 1 } else { high = mid }
        }
        let index = low
        guard index < pages.count, let hits = pages[index].result?.hits else { return false }
        let hit = hits[ordinal - (index == 0 ? 0 : pages[index - 1].hitEnd)]
        let location = Location(page: index, hit: hit)
        guard let first = livePage(index, view: view), let last = livePage(location.end, view: view) else { return false }
        let start = PagePosition(node: first, y: hit.firstY, x: hit.firstX, garbage: false)
        let end = PagePosition(node: last, y: hit.lastY, x: hit.lastX, garbage: false)
        let store = view.grid.pointer(to: \.tracked_pins)!
        guard screens[screen].selection.track(from: start, to: end, in: store, rectangle: false, create: {
            TrackedPins.create(store)
        }) else { return false }
        selected = target
        current = location
        if !visibleMatch(location) {
            view.grid.navigate(.pin, amount: 0, target: start, reader: view.pages.reader)
            view.images_dirty.pointee = true
            let height = Int(view.grid.pointee.rows)
            let row = min(pages[index].first + Int(hit.firstY), view.grid.pointee.total_rows - height)
            visiblePage = index
            while visiblePage > 0 && pages[visiblePage].first > row { visiblePage -= 1 }
            visible = row..<(row + height)
        }
        needsPaint = true
        return true
    }
}
