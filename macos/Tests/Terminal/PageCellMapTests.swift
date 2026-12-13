import GhosttyKit
import Testing
@testable import Ghostty

struct PageCellMapTests {
    // Original Zig page image. Every key starts at slot 7 and wraps around.
    // The metadata bytes were generated independently with std.hash.Wyhash.
    private let entries: [(UInt32, UInt8)] = [
        (64, 168), (96, 135), (208, 163), (320, 134), (328, 166), (376, 178), (424, 210), (448, 242)
    ]
    private let layout = PageCellMapLayout(metadata: 4, keys: 12, values: 44, capacity: 8)

    @Test func fullLegacyClusterSurvivesRemovalAndRelocation() {
        let original = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 8)
        let copy = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 8)
        defer { original.deallocate(); copy.deallocate() }
        original.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
        original.storeBytes(of: UInt32(8), as: UInt32.self)
        for (index, pair) in entries.enumerated() {
            let slot = (index + 7) % 8
            original.storeBytes(of: pair.1, toByteOffset: 4 + slot, as: UInt8.self)
            original.storeBytes(of: pair.0, toByteOffset: 12 + slot * 4, as: UInt32.self)
            original.storeBytes(of: UInt16(index + 1), toByteOffset: 44 + slot * 2, as: UInt16.self)
        }
        let source = PageCellMap<UInt16>(base: original, layout: layout)
        for removed in entries.indices {
            copy.copyMemory(from: original, byteCount: 64)
            let table = PageCellMap<UInt16>(base: copy, layout: layout)
            #expect(table.lookup(456) == nil)
            #expect(table.take(entries[removed].0) == UInt16(removed + 1))
            table.insert(456, 99)
            table.move(from: 456, to: entries[removed].0)
            for (index, pair) in entries.enumerated() {
                #expect(source.lookup(pair.0) == UInt16(index + 1))
                #expect(table.lookup(pair.0) == (index == removed ? 99 : UInt16(index + 1)))
            }
            #expect(table.size.pointee == 8)
        }
    }

    @Test func replacingALinkAtItsLoadLimitKeepsItsCount() {
        let memory = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 8)
        defer { memory.deallocate() }
        memory.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
        let table = PageCellMap<UInt16>(base: memory, layout: layout)
        for pair in entries.prefix(6) {
            let inserted = table.update(pair.0, 7, limit: 6)
            #expect(inserted.stored && inserted.previous == nil)
        }
        #expect(!table.update(456, 8, limit: 6).stored)
        let replacement = table.update(entries[2].0, 8, limit: 6)
        #expect(replacement.stored && replacement.previous == 7)
        #expect(table.lookup(entries[2].0) == 8)
        #expect(table.size.pointee == 6)
    }

    @Test func suffixRecordMatchesRelocatablePageFormat() {
        typealias Suffix = PageGraphemes.Suffix
        #expect(MemoryLayout<Suffix>.stride == 16)
        #expect(MemoryLayout<Suffix>.alignment == 8)
        #expect(MemoryLayout<Suffix>.offset(of: \Suffix.count) == 0)
        #expect(MemoryLayout<Suffix>.offset(of: \Suffix.offset) == 8)
    }
}
