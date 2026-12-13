import Synchronization

// The screen embeds these two links in each page. Readers may follow them
// directly, including iterators finishing a detached chain during reflow.
nonisolated enum PageChain {
    typealias Page = UnsafeMutablePointer<HistoryNodeRecord>
    typealias Chain = UnsafeMutablePointer<ScreenPageChain>

    // Whole-chain replacement can install a separately built chain. Give every
    // mutation a distinct stamp, including detachments before page reclamation.
    private static let versions = Atomic<UInt64>(0)

    static func changed(_ chain: Chain) {
        chain.pointee.topology = versions.wrappingAdd(1, ordering: .relaxed).newValue
    }

    private static func connect(_ chain: Chain, _ previous: Page?, _ next: Page?) {
        if let previous { previous.pointee.next = next } else { chain.pointee.first = next }
        if let next { next.pointee.prev = previous } else { chain.pointee.last = previous }
    }

    static func insert(_ chain: Chain, after previous: Page?, page: Page) {
        changed(chain)
        let next = if let previous { previous.pointee.next } else { chain.pointee.first }
        connect(chain, previous, page)
        connect(chain, page, next)
    }

    static func remove(_ chain: Chain, page: Page) {
        changed(chain)
        connect(chain, page.pointee.prev, page.pointee.next)
    }

    static func replace(_ chain: Chain, page: Page, with replacement: Page, pins: UnsafePointer<TrackedPinStorage>) {
        let state = pins.pointee
        for index in 0..<state.count {
            let pin = state.items![index]!
            if pin.pointee.node == page {
                pin.pointee.node = replacement
            }
        }
        changed(chain)
        connect(chain, page.pointee.prev, replacement)
        connect(chain, replacement, page.pointee.next)
    }

    static func split(_ chain: Chain, page: Page, at row: UInt16, tail: Page, pins: UnsafePointer<TrackedPinStorage>) {
        let state = pins.pointee
        for index in 0..<state.count {
            let pin = state.items![index]!
            if pin.pointee.node == page && pin.pointee.y >= row {
                pin.pointee.node = tail
                pin.pointee.y -= row
            }
        }
        insert(chain, after: page, page: tail)
    }

    // Transfer the old chain as a unit. Reflow continues reading its links,
    // while newly written pages belong exclusively to the replacement chain.
    static func reset(_ chain: Chain, to page: Page?) -> Page? {
        changed(chain)
        let first = chain.pointee.first
        chain.pointee.first = page
        chain.pointee.last = page
        if let page {
            page.pointee.prev = nil
            page.pointee.next = nil
        }
        return first
    }
}
