import Darwin

/// Scratch buffers have no node or serial. A page acquires those only after
/// its mapping succeeds, so failed checkouts never publish partial state.
nonisolated struct HistoryPageBuffer {
    let memory: UnsafeMutableRawPointer
    let length: Int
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

    private func borrowBuffer(bytes: Int, pooled: Bool, clear: Bool) -> HistoryPageBuffer? {
        let buffers = pools.buffers
        let capacity = pooled ? buffers.item_size : bytes
        let memory = pooled ? buffers.checkout(vmTag: pools.vm_tag) : buffers.allocateItem(bytes: bytes, vmTag: pools.vm_tag)
        guard let memory else { return nil }
        let advice = pooled && pools.vm_advice ? ScreenPageMemory.reuse(memory, bytes: capacity) : 0
        if clear { memset(memory, 0, capacity) }
        return .init(memory: memory, length: capacity, reuseError: advice, pooled: pooled)
    }

    func borrowScratch(required: Int, rawBytes: Int) -> HistoryPageBuffer? {
        borrowBuffer(bytes: rawBytes, pooled: required <= pools.buffers.item_size, clear: false)
    }

    func acquire(bytes: Int, exact: Bool, total: UnsafeMutablePointer<Int>?) -> (PageChain.Page, HistoryPageBuffer)? {
        let pooled = !exact && bytes <= pools.buffers.item_size
        guard let storage = pools.nodes.checkout(vmTag: 0) else { return nil }
        guard let buffer = borrowBuffer(bytes: bytes, pooled: pooled, clear: pools.clear_fresh) else {
            pools.nodes.recycle(storage)
            return nil
        }
        total?.pointee += buffer.length
        return (storage.bindMemory(to: HistoryNodeRecord.self, capacity: 1), buffer)
    }

    enum ReturnMode: UInt8 { case reclaim, retain, release }

    func destroy(_ node: PageChain.Page, mode: ReturnMode, total: UnsafeMutablePointer<Int>?) {
        let mapping = node.pointee.header.memory
        let buffer = HistoryPageBuffer(memory: mapping.memory, length: mapping.length, reuseError: 0, pooled: node.pointee.pooled)
        total?.pointee -= buffer.pooled ? pools.buffers.item_size : buffer.length
        returnBuffer(buffer, dirty: buffer.length, mode: mode)
        node.deinitialize(count: 1)
        pools.nodes.recycle(UnsafeMutableRawPointer(node))
    }

    func returnBuffer(_ allocation: HistoryPageBuffer, dirty: Int, mode: ReturnMode) {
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
