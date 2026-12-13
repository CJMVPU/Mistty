nonisolated struct HistoryEdges {
    let chain: PageChain.Chain
    var prefix: PageChain.Chain?
    let pins: UnsafePointer<TrackedPinStorage>
    let bytes: UnsafeMutablePointer<Int>
    let total: UnsafeMutablePointer<Int>
    var activeRows: UInt16
    var returnMode: HistoryPageLifetime.ReturnMode
}

nonisolated struct HistoryTail {
    var edges: HistoryEdges
    let viewport: UnsafeMutablePointer<PagePosition>
    let modeStorage: UnsafeMutablePointer<UInt8>
    let viewportOffset: UnsafeMutablePointer<Int>?
    let serial: UnsafeMutablePointer<UInt64>
    let count: HistoryRowCount
    let byteLimit: Int
    let dimensions: Int
    var appended: PageChain.Page?
}

nonisolated extension HistoryNodeStorage {
    var dimensions: Int { layout.mapping_offset + MemoryLayout<PhysicalPageHeader>.offset(of: \.size)! }
}

// A height transaction may lend a prepared tail and retain detached pages in
// its checkpoint. Ordinary scrolling uses the same limits and pin maintenance.
nonisolated struct HistoryRowCount {
    let total: UnsafeMutablePointer<Int>
    let activity: UnsafeMutablePointer<UInt64>
    let limit: Int

    static func mark(_ activity: UnsafeMutablePointer<UInt64>, by amount: Int = 1) {
        activity.pointee = (activity.pointee &+ UInt64(amount)) & 0x0000_ffff_ffff_ffff
    }

    func mark(_ amount: Int = 1) { Self.mark(activity, by: amount) }

    // A caller with a resident page (or a staged header) can expose zero-filled
    // rows directly while the history limit permits them.
    func expose(_ page: UnsafeMutablePointer<PhysicalPageHeader>, active: UInt16, requested: Int) -> Int {
        let unused = Int(page.pointee.capacity.rows - page.pointee.size.rows)
        guard unused > 0 else { return 0 }
        let used = total.pointee - Int(active)
        let maximum = UInt(bitPattern: limit)
        guard used < 0 || UInt(used) < maximum else { return 0 }
        let budget = used < 0 ? -used : Int(clamping: maximum - UInt(used))
        let added = min(requested, unused, budget)
        page.pointee.size.rows += UInt16(added)
        total.pointee += added
        mark(added)
        return added
    }
}

nonisolated extension HistoryPageChain {
    static func standardCapacity(width: UInt16) -> HistoryCapacity {
        var capacity = HistoryCapacity.standard
        if !PageStoreLayout.adjust(&capacity, columns: width) { capacity.cols = width }
        return capacity
    }

    static func standardLayout(width: UInt16) -> PhysicalPageLayout {
        ScreenPageHeader.layout(standardCapacity(width: width))
    }

    func grow(_ state: inout HistoryTail, count: Int, width: UInt16,
              reserved: PageChain.Chain? = nil) -> Bool {
        let limit = UInt(bitPattern: state.count.limit)
        var layout: PhysicalPageLayout?
        var remaining = count
        while remaining > 0 {
            let edges = state.edges
            let last = edges.chain.pointee.last!
            let page = header(last)
            let unused = Int(page.pointee.capacity.rows - page.pointee.size.rows)
            if unused > 0 {
                // Expose consecutive default rows together, stopping before the
                // next row could make a complete history page eligible for trim.
                if edges.prefix == nil { _ = resident(last) }
                let added = state.count.expose(page, active: edges.activeRows, requested: remaining)
                if added == 0 {
                    // Crossing the line limit may retire a page on this row.
                    page.pointee.size.rows += 1
                    state.count.total.pointee += 1
                    state.count.mark()
                    remaining -= 1
                } else {
                    remaining -= added
                }
                state.appended = nil
                state.edges.returnMode = .retain
            } else {
                state.count.mark()
                if layout == nil { layout = Self.standardLayout(width: width) }
                guard let next = appendRow(layout!, to: &state, reserved: reserved) else { return false }
                state.appended = next
                remaining -= 1
            }
            let history = edges.total.pointee - Int(edges.activeRows)
            if history > 0, UInt(history) > limit {
                let removed = trim(state.edges, maximum: limit, byBytes: false)
                if removed > 0 {
                    state.count.mark()
                    state.fixViewport(afterRemoving: removed)
                }
            }
        }
        return true
    }
}

nonisolated extension HistoryTail {
    var viewportMode: ScreenViewport.Mode {
        get { ScreenViewport.Mode(rawValue: modeStorage.pointee)! }
        nonmutating set { modeStorage.pointee = newValue.rawValue }
    }

    func fixViewport(afterRemoving count: Int) {
        var view = ScreenViewport(chain: edges.chain.pointee, anchor: viewport, reader: nil,
                                  dimensions: dimensions, total: edges.total.pointee, height: Int(edges.activeRows),
                                  offset: viewportOffset?.pointee ?? 0, mode: modeStorage.pointee, cached: viewportOffset != nil)
        view.navigate(.removed, amount: UInt(count), target: nil)
        modeStorage.pointee = view.mode
        viewportOffset?.pointee = view.offset
    }
}
