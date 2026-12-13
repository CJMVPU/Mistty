import Darwin
import OSLog

// Pages retain their raw mapping. The block is published only after it has
// been encoded, copied into an exact allocation, and the mapping reclaimed.
nonisolated enum HistoryPageResidency {
    enum Attempt: UInt8 { case alreadyCompressed, declined, compressed }

    private static let logger = Logger()

    static func report(_ status: Int32, reuse: Bool) {
        if reuse {
            logger.warning("madvise(FREE_REUSE) failed errno=\(status)")
        } else {
            logger.warning("madvise(FREE_REUSABLE) failed errno=\(status)")
        }
    }

    static func scratchBytes(for length: Int) -> Int {
        guard length > MemoryLayout<HistoryCompressedBlock>.stride, length <= 0x7e000000 else { return 0 }
        return length - MemoryLayout<HistoryCompressedBlock>.stride - 1
    }

    static func compress(_ node: UnsafeMutableRawPointer, using config: UnsafePointer<HistoryCompression>) -> Attempt {
        let context = config.pointee
        let block = (node + context.layout.residency_offset).assumingMemoryBound(to: HistoryCompressedBlock.self)
        guard block.pointee.encoded == nil else { return .alreadyCompressed }
        let raw = (node + context.layout.mapping_offset).load(as: HistoryRawMapping.self)
        let required = scratchBytes(for: raw.length)
        guard required > 0 else { return .declined }

        let lifetime = HistoryPageLifetime(pools: context.pools)
        guard let scratch = lifetime.borrowScratch(required: required, rawBytes: raw.length) else { return .declined }
        if scratch.reuseError != 0 { HistoryPageResidency.report(scratch.reuseError, reuse: true) }
        let length = encodeHistoryLZ4(raw.memory, raw.length, scratch.memory, required, nil)
        let encoded = length > 0 ? ScreenMemory(owner: context.allocator).allocate(length, alignment: 1) : nil
        if let encoded { encoded.copyMemory(from: scratch.memory, byteCount: length) }
        lifetime.returnBuffer(scratch, dirty: length > 0 && encoded != nil ? length : required, mode: .reclaim)
        guard let encoded else { return .declined }

        guard discard(raw, context: context) else {
            ScreenMemory(owner: context.allocator).release(encoded, length, alignment: 1)
            return .declined
        }
        block.pointee = .init(encoded: encoded, length: length, allocator: context.allocator)
        return .compressed
    }

    // Diagnostics may inspect metadata on a discarded mapping but never its bytes.
    static func stats(first: UnsafeMutablePointer<ScreenPageLinks>?, layout: HistoryNodeLayout) -> HistoryMemoryStats {
        var result = HistoryMemoryStats()
        var current = first
        while let node = current {
            current = node.pointee.next
            let base = UnsafeRawPointer(node)
            let length = (base + layout.mapping_offset).load(as: HistoryRawMapping.self).length
            let block = (base + layout.residency_offset).load(as: HistoryCompressedBlock.self)
            let pooled = base.load(fromByteOffset: layout.ownership_offset, as: UInt8.self) == 0
            // Each live mapping is disjoint, so these totals fit the process address space.
            result.raw_bytes &+= length
            result.resident_backing_bytes &+= pooled ? layout.pool_bytes : length
            if block.encoded == nil {
                result.resident_pages &+= 1
            } else {
                result.compressed_pages &+= 1
                result.decommitted_raw_bytes &+= length
                result.encoded_bytes &+= block.length
            }
        }
        result.resident_raw_bytes = result.raw_bytes - result.decommitted_raw_bytes
        result.resident_backing_bytes -= result.decommitted_raw_bytes
        return result
    }

    private static func discard(_ raw: HistoryRawMapping, context: HistoryCompression) -> Bool {
        if let allow = context.allow_discard, !allow() { return false }
        if context.simulate_reclaim { memset(raw.memory, 0, raw.length); return true }
        guard context.pools.vm_advice else { return false }
        let error = ScreenPageMemory.discard(raw.memory, bytes: raw.length, dirty: raw.length, clear: false)
        if error != 0 { HistoryPageResidency.report(error, reuse: false) }
        return error == 0
    }

    static func makeResident(
        _ block: UnsafeMutablePointer<HistoryCompressedBlock>, into raw: HistoryRawMapping,
        advise: Bool
    ) {
        let status = restore(block, into: raw, preserving: true, advise: advise)
        precondition(status == 0, "Failed to restore compressed terminal page")
    }

    static func restore(
        _ block: UnsafeMutablePointer<HistoryCompressedBlock>, into raw: HistoryRawMapping,
        preserving: Bool, advise: Bool
    ) -> UInt8 {
        let current = block.pointee
        guard let encoded = current.encoded else { return 0 }
        if advise {
            let error = ScreenPageMemory.reuse(raw.memory, bytes: raw.length)
            if error != 0 { HistoryPageResidency.report(error, reuse: true) }
        }
        if preserving {
            let code = decodeHistoryLZ4(encoded, current.length, raw.memory, raw.length)
            if code != 0 { return code }
        }
        ScreenMemory(owner: current.allocator).release(encoded, current.length, alignment: 1)
        block.pointee = .init()
        return 0
    }

    // The copy and its temporary mapping live until the synchronous read returns.
    static func withPreservedPage<Result>(
        _ header: UnsafeMutablePointer<PhysicalPageHeader>, block: HistoryCompressedBlock,
        allocator: HistoryBlockAllocator,
        read: (UnsafeMutablePointer<PhysicalPageHeader>) -> Result
    ) -> Result? {
        guard block.encoded != nil else { return read(header) }
        var copy = header.pointee
        let status = snapshot(block, into: &copy.memory, allocator: allocator)
        if status == 5 { return nil }
        precondition(status == 0, "Failed to decode compressed terminal page")
        defer { ScreenMemory(owner: allocator).release(copy.memory.memory, copy.memory.length, alignment: ScreenPageMemory.pageSize) }
        return withUnsafeMutablePointer(to: &copy, read)
    }

    // A read-only search page decodes into independent aligned storage. The
    // node's mapping, compressed bytes and state are untouched on all exits.
    static func snapshot(
        _ block: HistoryCompressedBlock, into raw: inout HistoryRawMapping,
        allocator: HistoryBlockAllocator
    ) -> UInt8 {
        guard let memory = ScreenMemory(owner: allocator).allocate(raw.length, alignment: ScreenPageMemory.pageSize) else { return 5 }
        let code = decodeHistoryLZ4(block.encoded, block.length, memory, raw.length)
        if code != 0 {
            ScreenMemory(owner: allocator).release(memory, raw.length, alignment: ScreenPageMemory.pageSize)
            return code
        }
        raw.memory = memory
        return 0
    }
}
