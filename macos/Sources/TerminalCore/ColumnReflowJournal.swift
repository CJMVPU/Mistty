import Darwin
import Dispatch
import Synchronization

// A single writer advances over immutable source pages while the encoder
// backs up completed pages. Slots have stable addresses. The writer submits
// disjoint ranges; finish() joins every range before either chain can be freed.
nonisolated final class ColumnReflowJournal: @unchecked Sendable {
    private struct Entry {
        let raw: HistoryRawMapping
        var backup: UnsafeMutableRawPointer?
        var length = 0
    }

    private let entries: UnsafeMutablePointer<Entry>
    private let output: UnsafeMutableRawPointer
    private let workspace: UnsafeMutableRawPointer
    private let zeroMapping: UnsafeMutableRawPointer
    private let capacity: Int
    private let maximum: Int
    private let simulate: Bool
    private let queue = DispatchQueue(label: "mistty.reflow.compression", qos: .userInitiated)
    private let batches = DispatchSemaphore(value: 3)
    private let shortfall = Atomic<Int>(0)
    private var count = 0
    private var submitted = 0
    private var claimed = 0

    static func open(_ chain: ScreenPageChain, bytes: Int, context: HistoryCompression) -> ColumnReflowJournal? {
        guard bytes > 32 * 1_024 * 1_024, context.pools.vm_advice || context.simulate_reclaim else { return nil }
        var count = 0, largest = 0
        var current = chain.first
        while let page = current {
            if let raw = warmMapping(page, layout: context.layout) {
                count += 1
                largest = max(largest, raw.length)
            }
            current = page.pointee.next
        }
        return ColumnReflowJournal(pages: count, largest: largest, simulate: context.simulate_reclaim)
    }

    private static func warmMapping(_ page: PageChain.Page, layout: HistoryNodeLayout) -> HistoryRawMapping? {
        let base = UnsafeRawPointer(page)
        guard (base + layout.residency_offset).load(as: HistoryCompressedBlock.self).encoded == nil else { return nil }
        return (base + layout.mapping_offset).load(as: HistoryRawMapping.self)
    }

    init?(pages: Int, largest: Int, simulate: Bool) {
        guard pages > 0, largest > 0,
              let slots = malloc(pages * MemoryLayout<Entry>.stride) else { return nil }
        let buffer = malloc(largest)
        let codec = malloc(historyLZ4WorkspaceSize())
        let zero = mmap(nil, largest, PROT_READ, MAP_PRIVATE | MAP_ANON, -1, 0)
        guard let buffer, let codec, let zero, zero != MAP_FAILED else {
            free(slots)
            free(buffer)
            free(codec)
            if let zero, zero != MAP_FAILED { ScreenPageMemory.unmap(zero, bytes: largest) }
            return nil
        }
        entries = slots.bindMemory(to: Entry.self, capacity: pages)
        output = buffer
        workspace = codec
        zeroMapping = zero
        capacity = pages
        maximum = largest
        self.simulate = simulate
    }

    func reclaim(_ page: PageChain.Page, staged: Int, context: HistoryCompression) {
        guard staged - claimed + shortfall.load(ordering: .relaxed) > 4 * 1_024 * 1_024,
              let raw = Self.warmMapping(page, layout: context.layout),
              context.allow_discard?() != false else { return }
        append(raw)
    }

    func append(_ raw: HistoryRawMapping) {
        // Mach may round unaligned operations. Only replace complete VM pages
        // within an exclusively owned writable mapping, including pooled ones.
        let mask = ScreenPageMemory.pageSize - 1
        guard count < capacity, raw.length > 32, raw.length <= maximum, raw.length & mask == 0,
              Int(bitPattern: raw.memory) & mask == 0 else { return }
        (entries + count).initialize(to: Entry(raw: raw))
        claimed += raw.length
        count += 1
        if count - submitted == 8 { submit() }
    }

    private func submit() {
        guard count > submitted else { return }
        let range = submitted..<count
        submitted = count
        batches.wait()
        queue.async {
            for index in range { self.compress(self.entries + index) }
            self.batches.signal()
        }
    }

    private func compress(_ entry: UnsafeMutablePointer<Entry>) {
        let raw = entry.pointee.raw
        let length = encodeHistoryLZ4(raw.memory, raw.length, output, raw.length - 32, workspace)
        guard length > 0, let backup = malloc(length) else {
            shortfall.wrappingAdd(raw.length, ordering: .relaxed)
            return
        }
        backup.copyMemory(from: output, byteCount: length)
        if simulate {
            memset(raw.memory, 0, raw.length)
        } else {
            // The kernel replaces the destination's physical backing in place.
            // The zero mapping is immutable. Neither a successful copy nor a
            // later system purge can change the separately owned encoded block.
            let result = mach_vm_copy(mach_task_self_, UInt64(UInt(bitPattern: zeroMapping)),
                                      UInt64(raw.length), UInt64(UInt(bitPattern: raw.memory)))
            if result != KERN_SUCCESS {
                // Even a partial kernel copy can be undone from the saved bytes.
                Self.restore(backup, length: length, into: raw)
                free(backup)
                shortfall.wrappingAdd(raw.length, ordering: .relaxed)
                return
            }
        }
        entry.pointee.backup = backup
        entry.pointee.length = length
        shortfall.wrappingAdd(length, ordering: .relaxed)
    }

    func finish() {
        submit()
        if count > 0 { queue.sync {} }
    }

    private static func restore(_ backup: UnsafeRawPointer, length: Int, into raw: HistoryRawMapping) {
        let status = decodeHistoryLZ4(backup, length, raw.memory, raw.length)
        precondition(status == 0, "Invalid column reflow backup")
    }

    // Called only after finish(). Restoration uses the original virtual
    // address and the existing backup. It never allocates.
    func restore() -> Int {
        var restored = 0
        for index in 0..<count {
            let entry = entries[index]
            if let backup = entry.backup {
                Self.restore(backup, length: entry.length, into: entry.raw)
                restored += 1
            }
        }
        return restored
    }

    deinit {
        for index in 0..<count { free(entries[index].backup) }
        entries.deinitialize(count: count)
        free(entries)
        free(output)
        free(workspace)
        ScreenPageMemory.unmap(zeroMapping, bytes: maximum)
    }
}
