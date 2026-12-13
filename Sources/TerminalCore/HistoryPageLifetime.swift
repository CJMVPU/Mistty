import Darwin

nonisolated struct HistoryPageAllocation {
    var node: UnsafeMutableRawPointer?
    let memory: UnsafeMutableRawPointer
    var length: Int
    var serial: UInt64 = 0
    let reuseError: Int32
    let pooled: Bool
}

nonisolated struct HistoryPageLifetime {
    let pools: HistoryPagePools

    func initialize(nodes: Int, buffers: Int) -> Bool {
        if nodes != 0, !pools.nodes.start(count: nodes, vmTag: 0) { return false }
        if buffers != 0, !pools.buffers.start(count: buffers, vmTag: pools.vm_tag) {
            pools.nodes.close()
            return false
        }
        return true
    }

    func close() {
        pools.buffers.close()
        pools.nodes.close()
    }

    func trim(nodes: Int, buffers: Int) {
        pools.buffers.trim(keeping: buffers)
        pools.nodes.trim(keeping: nodes)
    }

    private func borrowBuffer(bytes: Int, pooled: Bool, clear: Bool) -> HistoryPageAllocation? {
        let buffers = pools.buffers
        let capacity = pooled ? buffers.item_size : bytes
        let memory = pooled ? buffers.checkout(vmTag: pools.vm_tag) : buffers.allocateItem(bytes: bytes, vmTag: pools.vm_tag)
        guard let memory else { return nil }
        let advice = pooled && pools.vm_advice ? ScreenPageMemory.reuse(memory, bytes: capacity) : 0
        if clear { memset(memory, 0, capacity) }
        return .init(node: nil, memory: memory, length: capacity, reuseError: advice, pooled: pooled)
    }

    func borrowScratch(required: Int, rawBytes: Int) -> HistoryPageAllocation? {
        borrowBuffer(bytes: rawBytes, pooled: required <= pools.buffers.item_size, clear: false)
    }

    func acquire(
        bytes: Int, exact: Bool, serial: inout UInt64, total: UnsafeMutablePointer<Int>?
    ) -> HistoryPageAllocation? {
        let pooled = !exact && bytes <= pools.buffers.item_size
        guard let node = pools.nodes.checkout(vmTag: 0) else { return nil }
        guard var allocation = borrowBuffer(bytes: bytes, pooled: pooled, clear: pools.clear_fresh) else {
            pools.nodes.recycle(node)
            return nil
        }
        allocation.node = node
        total?.pointee += allocation.length
        allocation.length = bytes
        allocation.serial = serial
        serial += 1
        return allocation
    }

    enum ReturnMode: UInt8 { case reclaim, retain, release }

    func destroy(_ allocation: HistoryPageAllocation, mode: ReturnMode, total: UnsafeMutablePointer<Int>?) {
        total?.pointee -= allocation.pooled ? pools.buffers.item_size : allocation.length
        returnBuffer(allocation, dirty: allocation.length, mode: mode)
        pools.nodes.recycle(allocation.node!)
    }

    func returnBuffer(_ allocation: HistoryPageAllocation, dirty: Int, mode: ReturnMode) {
        let buffers = pools.buffers
        if allocation.pooled {
            switch mode {
            case .release:
                // Teardown unmaps a buffer immediately. Touching its discarded
                // pages to clear them would first fault them back into memory.
                buffers.discard(allocation.memory)
            case .retain, .reclaim:
                if mode == .reclaim, pools.vm_advice {
                    ScreenPageHeader.clear(allocation.memory, bytes: buffers.item_size, vmTag: pools.vm_tag)
                } else { memset(allocation.memory, 0, dirty) }
                buffers.recycle(allocation.memory)
            }
        } else {
            buffers.releaseItem(allocation.memory, bytes: allocation.length, vmTag: pools.vm_tag)
        }
    }
}
