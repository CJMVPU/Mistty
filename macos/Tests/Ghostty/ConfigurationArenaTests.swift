import Testing
@testable import Ghostty

struct ConfigurationArenaTests {
    @Test func longLivedStringsSurviveAlignedGrowthAndAllocationFailure() throws {
        let arena = ConfigurationArena()
        let text = try #require(arena.allocate(33, alignment: 1))
        text.initializeMemory(as: UInt8.self, repeating: 0xA7, count: 33)
        let aligned = try #require(arena.allocate(8193, alignment: 8192))
        #expect(UInt(bitPattern: aligned) % 8192 == 0)
        #expect(!arena.resize(text, from: 33, to: 100))
        #expect(arena.allocate(Int.max, alignment: 4096) == nil)
        #expect(arena.allocate(64, alignment: 3) == nil)
        #expect(arena.resize(aligned, from: 8193, to: 100))
        #expect(arena.resize(aligned, from: 100, to: 8193))
        #expect(UnsafeRawBufferPointer(start: text, count: 33).allSatisfy { $0 == 0xA7 })
        #expect(arena.allocate(1, alignment: 1) != nil)
    }
}
