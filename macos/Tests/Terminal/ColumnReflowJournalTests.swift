import Darwin
import GhosttyKit
import Testing
@testable import Ghostty

struct ColumnReflowJournalTests {
    @Test func pendingBatchesRestoreEveryByteAtItsOriginalAddress() throws {
        let count = 29
        let bytes = ScreenPageMemory.pageSize * 3
        let total = bytes * count
        let memory = try #require(ScreenPageMemory.map(bytes: total, alignment: ScreenPageMemory.pageSize, tag: 0))
        defer { ScreenPageMemory.unmap(memory, bytes: total) }
        let journal = try #require(ColumnReflowJournal(pages: count, largest: bytes, simulate: false))
        let expected = (0..<total).map { UInt8(truncatingIfNeeded: ($0 / 256) ^ ($0 / bytes + 1)) }
        expected.withUnsafeBytes { memory.copyMemory(from: $0.baseAddress!, byteCount: total) }

        // Neither of these borrowed ranges consists of complete VM pages.
        journal.append(.init(memory: memory + 8, length: bytes))
        journal.append(.init(memory: memory, length: bytes - 8))
        for index in 0..<count { journal.append(.init(memory: memory + index * bytes, length: bytes)) }
        journal.finish()

        let cleared = UnsafeRawBufferPointer(start: memory, count: total).allSatisfy { $0 == 0 }
        #expect(cleared)
        // Dirty every copy-on-write mapping. Backups remain live even if the
        // kernel has already reclaimed or reused the former physical pages.
        memset(memory, 0xA5, total)
        let restored = journal.restore()
        #expect(restored == count)
        let matches = expected.withUnsafeBytes { memcmp(memory, $0.baseAddress!, total) == 0 }
        #expect(matches)
    }
}
