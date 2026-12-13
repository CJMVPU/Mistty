import Darwin
import Testing
@testable import Ghostty

struct ScreenPageHeaderTests {
    @Test func clearingAnOwnedMappingDropsItsPhysicalPages() throws {
        let pageSize = ScreenPageMemory.pageSize
        let pages = 8
        let bytes = pages * pageSize
        let tag: UInt8 = 240
        let memory = try #require(ScreenPageMemory.map(bytes: bytes, alignment: pageSize, tag: tag))
        defer { ScreenPageMemory.unmap(memory, bytes: bytes) }
        memset(memory, 0xa5, bytes)

        ScreenPageHeader.clear(memory, bytes: bytes, vmTag: tag)
        // Inspect before reading any contents, which would fault them back in.
        var residency = [CChar](repeating: 0, count: pages)
        try #require(mincore(memory, bytes, &residency) == 0)
        #expect(residency.allSatisfy { $0 & CChar(MINCORE_INCORE) == 0 })
        #expect(UnsafeRawBufferPointer(start: memory, count: bytes).allSatisfy { $0 == 0 })
    }

    @Test func clearingABorrowedSlicePreservesItsNeighbors() throws {
        let size = ScreenPageMemory.pageSize
        let memory = try #require(ScreenPageMemory.map(bytes: 3 * size, alignment: size, tag: 0))
        defer { ScreenPageMemory.unmap(memory, bytes: 3 * size) }
        memset(memory, 0xa5, 3 * size)
        let start = size - 1
        let end = 2 * size + 3
        ScreenPageHeader.clear(memory + start, bytes: end - start)
        let contents = UnsafeRawBufferPointer(start: memory, count: 3 * size)
        #expect(contents[..<start].allSatisfy { $0 == 0xa5 })
        #expect(contents[start..<end].allSatisfy { $0 == 0 })
        #expect(contents[end...].allSatisfy { $0 == 0xa5 })
    }
}
