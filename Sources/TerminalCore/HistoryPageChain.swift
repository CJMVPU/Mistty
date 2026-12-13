import Darwin

/// Owns the node, its mapping and its compressed block as one allocation.
nonisolated struct HistoryPageChain {
    typealias Node = PageChain.Page
    let context: HistoryNodeStorage
    private var lifetime: HistoryPageLifetime { .init(pools: context.pools) }

    func header(_ node: Node) -> UnsafeMutablePointer<PhysicalPageHeader> {
        (UnsafeMutableRawPointer(node) + context.layout.mapping_offset).assumingMemoryBound(to: PhysicalPageHeader.self)
    }

    func view(_ node: Node) -> HistoryPageView {
        HistoryPageView(borrowing: resident(node))
    }

    func cold(_ node: Node) -> UnsafeMutablePointer<HistoryCompressedBlock> {
        (UnsafeMutableRawPointer(node) + context.layout.residency_offset).assumingMemoryBound(to: HistoryCompressedBlock.self)
    }

    private func ownership(_ node: Node) -> UnsafeMutablePointer<UInt8> {
        (UnsafeMutableRawPointer(node) + context.layout.ownership_offset).assumingMemoryBound(to: UInt8.self)
    }

    func acquire(_ layout: PhysicalPageLayout, exact: Bool, serial: inout UInt64, total: UnsafeMutablePointer<Int>?) -> Node? {
        guard let allocation = lifetime.acquire(bytes: layout.total_size, exact: exact, serial: &serial, total: total) else { return nil }
        if allocation.reuseError != 0 { HistoryPageResidency.report(allocation.reuseError, reuse: true) }
        let node = allocation.node!.assumingMemoryBound(to: ScreenPageLinks.self)
        node.pointee = .init(prev: nil, next: nil, serial: allocation.serial)
        cold(node).pointee = .init()
        ownership(node).pointee = allocation.pooled ? 0 : 1
        let page = header(node)
        ScreenPageHeader.initialize(at: page, memory: allocation.memory, layout: layout, baseOffset: 0)
        page.pointee.size.rows = 0
        return node
    }

    func resident(_ node: Node) -> UnsafeMutablePointer<PhysicalPageHeader> {
        let page = header(node)
        let block = cold(node)
        if block.pointee.encoded != nil {
            HistoryPageResidency.makeResident(block, into: page.pointee.memory, advise: context.advise)
        }
        return page
    }

    private func discardCold(_ node: Node) {
        let block = cold(node)
        guard block.pointee.encoded != nil else { return }
        _ = HistoryPageResidency.restore(block, into: header(node).pointee.memory, preserving: false,
                                         advise: context.advise)
    }

    func release(_ node: Node, mode: HistoryPageLifetime.ReturnMode, total: UnsafeMutablePointer<Int>?) {
        discardCold(node)
        let mapping = header(node).pointee.memory
        let allocation = HistoryPageAllocation(node: UnsafeMutableRawPointer(node), memory: mapping.memory, length: mapping.length,
                                               reuseError: 0, pooled: ownership(node).pointee == 0)
        lifetime.destroy(allocation, mode: mode, total: total)
    }

    func release(_ chain: PageChain.Chain) {
        var next = PageChain.reset(chain, to: nil)
        while let node = next {
            next = node.pointee.next
            release(node, mode: .release, total: nil)
        }
    }

    /// Publish serials and byte counts only once the complete viewport exists.
    private func build(_ layout: PhysicalPageLayout, rows: UInt16, serial: inout UInt64, bytes: inout Int) -> ScreenPageChain? {
        var chain = ScreenPageChain()
        var nextSerial = serial
        var newBytes = 0
        var remaining = rows
        while remaining != 0 {
            let pooled = layout.total_size <= context.layout.pool_bytes
            guard ScreenAllocationProbe.page(pooled: pooled),
                  let node = acquire(layout, exact: false, serial: &nextSerial, total: &newBytes) else {
                release(&chain)
                return nil
            }
            let used = min(remaining, layout.capacity.rows)
            header(node).pointee.size.rows = used
            remaining -= used
            PageChain.insert(&chain, after: chain.last, page: node)
        }
        bytes = newBytes
        serial = nextSerial
        return chain
    }

    private func fits(_ node: Node, _ layout: PhysicalPageLayout) -> Bool {
        if layout.total_size <= context.layout.pool_bytes { return ownership(node).pointee == 0 }
        return ownership(node).pointee != 0 && header(node).pointee.memory.length == layout.total_size
    }

    private func clear(_ node: Node, layout: PhysicalPageLayout, keepResident: Bool = false) {
        let page = header(node)
        let raw = page.pointee.memory
        if keepResident {
            // A full tail receives text immediately. Keep these physical pages
            // writable so the next screenful does not fault them back in.
            memset(raw.memory, 0, retainedBytes(node))
        } else {
            ScreenPageHeader.clear(raw.memory, bytes: retainedBytes(node), vmTag: context.pools.vm_tag)
        }
        ScreenPageHeader.initialize(at: page, memory: raw.memory, layout: layout)
    }

    /// Acquire the new tail before detaching history, so an allocation failure
    /// also leaves viewport offsets and external tracked pins untouched.
    func appendRow(_ layout: PhysicalPageLayout, to state: inout HistoryTail, reserved: PageChain.Chain?) -> Node? {
        let edges = state.edges
        let chain = edges.chain
        let first = chain.pointee.first!
        let oldRows = Int(header(first).pointee.size.rows)
        let overBudget = UInt(edges.bytes.pointee + context.layout.pool_bytes) > UInt(bitPattern: state.byteLimit)
        let prune = overBudget && first != chain.pointee.last &&
            edges.total.pointee - oldRows + 1 >= Int(edges.activeRows)
        let recycle = prune && edges.prefix == nil && fits(first, layout)
        let next: Node
        if recycle {
            next = first
        } else if let reserved {
            next = reserved.pointee.first!
            PageChain.remove(reserved, page: next)
            edges.bytes.pointee += retainedBytes(next)
        } else {
            guard let fresh = acquire(layout, exact: false, serial: &state.serial.pointee, total: edges.bytes) else { return nil }
            next = fresh
        }

        if prune {
            PageChain.remove(chain, page: first)
            edges.total.pointee -= oldRows
            if state.viewportMode == .pin, let offset = state.viewportOffset {
                if offset.pointee < oldRows { state.viewportMode = .top } else { offset.pointee -= oldRows }
            }
            let pins = edges.pins.pointee
            for index in 0..<pins.count {
                let pin = pins.items![index]!
                if pin.pointee.node == UnsafeMutableRawPointer(first) {
                    pin.pointee.node = UnsafeMutableRawPointer(chain.pointee.first!)
                    pin.pointee.x = 0
                    pin.pointee.y = 0
                    pin.pointee.garbage = UnsafeMutableRawPointer(pin) != UnsafeMutableRawPointer(state.viewport)
                }
            }
            if let prefix = edges.prefix {
                edges.bytes.pointee -= retainedBytes(first)
                PageChain.insert(prefix, after: prefix.pointee.last, page: first)
            } else if recycle {
                let warmPoolBuffer = ownership(first).pointee == 0 && cold(first).pointee.encoded == nil
                discardCold(first)
                clear(first, layout: layout, keepResident: warmPoolBuffer)
                first.pointee.serial = state.serial.pointee
                state.serial.pointee += 1
            } else {
                release(first, mode: .reclaim, total: edges.bytes)
            }
        }
        header(next).pointee.size.rows = 1
        PageChain.insert(chain, after: chain.pointee.last, page: next)
        edges.total.pointee += 1
        state.edges.returnMode = recycle ? .reclaim : .retain
        return next
    }

    /// Erasing an explicitly selected page preserves the pin's validity.
    /// Automatic pruning marks its old content as lost before reanchoring it.
    func eraseEdge(_ node: Node, state: HistoryEdges, expired: Bool) {
        let next = node.pointee.next, previous = node.pointee.prev
        precondition((next == nil) != (previous == nil))
        remove(node, state: state, expired: expired, reanchor: previous ?? next!)
    }

    func remove(_ node: Node, state: HistoryEdges, expired: Bool, reanchor: Node) {
        let destination = UnsafeMutableRawPointer(reanchor)
        let pins = state.pins.pointee
        for index in 0..<pins.count {
            let pin = pins.items![index]!
            guard pin.pointee.node == UnsafeMutableRawPointer(node) else { continue }
            pin.pointee.node = destination
            pin.pointee.x = 0
            pin.pointee.y = 0
            if expired { pin.pointee.garbage = true }
        }
        PageChain.remove(state.chain, page: node)
        if let prefix = state.prefix {
            state.bytes.pointee -= retainedBytes(node)
            PageChain.insert(prefix, after: prefix.pointee.last, page: node)
        } else {
            release(node, mode: state.returnMode, total: state.bytes)
        }
    }

    /// A page that straddles the viewport stays whole, even when the limit is
    /// smaller than its historical part. Reading its header leaves cold data cold.
    func trim(_ state: HistoryEdges, maximum: UInt, byBytes: Bool) -> Int {
        let before = state.total.pointee, active = Int(state.activeRows)
        while state.total.pointee > active, let first = state.chain.pointee.first {
            let history = state.total.pointee - active
            guard UInt(byBytes ? state.bytes.pointee : history) > maximum else { break }
            let rows = Int(header(first).pointee.size.rows)
            guard rows <= history, first.pointee.next != nil else { break }
            eraseEdge(first, state: state, expired: true)
            state.total.pointee -= rows
        }
        return before - state.total.pointee
    }

    func retainedBytes(_ node: Node) -> Int {
        ownership(node).pointee == 0 ? context.layout.pool_bytes : header(node).pointee.memory.length
    }

    /// Keep a suffix of suitable live mappings. When optional normalization
    /// runs out of memory, the existing active rows always fit their own pages.
    func blank(_ chain: PageChain.Chain, layout: PhysicalPageLayout, rows: UInt16,
               serial: inout UInt64, bytes: inout Int) -> Bool {
        guard chain.pointee.first != nil else {
            guard let fresh = build(layout, rows: rows, serial: &serial, bytes: &bytes) else { return false }
            chain.pointee = fresh
            return true
        }

        let count = (Int(rows) + Int(layout.capacity.rows) - 1) / Int(layout.capacity.rows)
        var probe = chain.pointee.last
        var matching = 0
        while matching < count, let node = probe, fits(node, layout) {
            matching += 1
            probe = node.pointee.prev
        }

        if matching < count, let fresh = build(layout, rows: rows, serial: &serial, bytes: &bytes) {
            release(chain)
            chain.pointee = fresh
        } else {
            resetSuffix(chain, layout: matching == count ? layout : nil, rows: rows, serial: &serial, bytes: &bytes)
        }
        lifetime.trim(nodes: count, buffers: count)
        return true
    }

    private func resetSuffix(_ chain: PageChain.Chain, layout: PhysicalPageLayout?, rows: UInt16,
                             serial: inout UInt64, bytes: inout Int) {
        var remaining = rows
        var node = chain.pointee.last!
        bytes = 0
        while true {
            let page = header(node)
            let used: UInt16
            discardCold(node)
            if let layout {
                // The final page contains the possibly short tail of the viewport.
                used = (remaining - 1) % layout.capacity.rows + 1
                clear(node, layout: layout)
            } else {
                used = min(remaining, page.pointee.size.rows)
                let columns = page.pointee.size.cols
                ScreenPageHeader.reset(page)
                page.pointee.size.cols = columns
            }
            page.pointee.size.rows = used
            bytes += retainedBytes(node)
            remaining -= used
            if remaining == 0 { break }
            node = node.pointee.prev!
        }

        if let previous = node.pointee.prev {
            var history = ScreenPageChain(first: chain.pointee.first, last: previous)
            previous.pointee.next = nil
            node.pointee.prev = nil
            chain.pointee.first = node
            release(&history)
        }
        var live: Node? = node
        while let page = live {
            page.pointee.serial = serial
            serial += 1
            live = page.pointee.next
        }
    }
}

nonisolated struct HistoryGridClone {
    let grid: UnsafeMutablePointer<ScreenGridStorage>
    let source: HistoryClone
    let allocator: UnsafeMutableRawPointer
}

nonisolated extension HistoryPageChain {
    // RowCopyError uses the other nonzero values in the clone ABI.
    private static var cloneAllocationFailure: UInt8 { 9 }

    // The caller owns the private chain and registry on every exit. Link each
    // allocation before a fallible transfer so a partially copied page is reclaimed.
    func clone(_ state: HistoryGridClone, from top: PagePosition, through bottom: PagePosition?,
               standard: HistoryCapacity) -> UInt8 {
        var source = top.node!, start = top.y
        if let bottom {
            while true {
                let page = header(source)
                let last = source == bottom.node
                let end = last ? bottom.y + 1 : page.pointee.size.rows
                guard let target = appendClonePage(page.pointee.capacity, state: state) else { return Self.cloneAllocationFailure }
                let input = view(source)
                let output = view(target)
                do {
                    try output.copyRows(from: input, start: start, end: end, suffix: false)
                } catch { return error.rawValue }
                state.grid.pointee.total_rows += Int(end - start)
                guard clonePins(state, source: source, target: target, rows: start..<end) else { return Self.cloneAllocationFailure }
                if last { break }
                source = source.pointee.next!
                start = 0
            }
        }
        // Fresh mappings and the unused tail of each copy contain blank rows.
        // Expand whole spans up to the active height without growing row by row.
        while state.grid.pointee.total_rows < Int(state.grid.pointee.rows) {
            let node: Node
            if let last = state.grid.pointee.pages.last, header(last).pointee.size.rows < header(last).pointee.capacity.rows {
                node = last
            } else {
                guard let next = appendClonePage(standard, state: state) else { return Self.cloneAllocationFailure }
                node = next
            }
            let page = header(node)
            let extra = min(Int(page.pointee.capacity.rows - page.pointee.size.rows), Int(state.grid.pointee.rows) - state.grid.pointee.total_rows)
            page.pointee.size.rows += UInt16(extra)
            state.grid.pointee.total_rows += extra
        }
        state.grid.pointee.viewport_pin.pointee.node = UnsafeMutableRawPointer(state.grid.pointee.pages.first!)
        state.grid.pointee.viewport_pin.pointee.x = 0
        state.grid.pointee.viewport_pin.pointee.y = 0
        state.grid.pointee.viewport_pin.pointee.garbage = false
        return 0
    }

    private func appendClonePage(_ capacity: HistoryCapacity, state: HistoryGridClone) -> Node? {
        guard let node = acquire(ScreenPageHeader.layout(capacity), exact: false, serial: &state.grid.pointee.page_serial, total: &state.grid.pointee.page_size) else { return nil }
        PageChain.insert(&state.grid.pointee.pages, after: state.grid.pointee.pages.last, page: node)
        return node
    }

    private func clonePins(_ state: HistoryGridClone, source: Node, target: Node, rows: Range<UInt16>) -> Bool {
        guard let remap = state.source.remap else { return true }
        let pins = state.source.source.pointee.tracked_pins
        for index in 0..<pins.count {
            let original = pins.items![index]!
            let value = original.pointee
            guard value.node == UnsafeMutableRawPointer(source), rows.contains(value.y) else { continue }
            guard let slot = TrackedPins.create(&state.grid.pointee.tracked_pins, state.allocator) else { return false }
            slot.pointee.node = UnsafeMutableRawPointer(target)
            slot.pointee.y = value.y - rows.lowerBound
            slot.pointee.x = value.x
            slot.pointee.garbage = value.garbage
            guard state.source.record(remap, original, slot) else { return false }
        }
        return true
    }
}
