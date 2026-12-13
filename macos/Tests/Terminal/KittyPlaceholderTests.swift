import Testing
@testable import Ghostty

struct KittyPlaceholderTests {
    @Test func protocolIndexesMatchTheOrderedDiacriticList() {
        let marks = KittyPlaceholder.marks
        #expect(marks.count == 297)
        #expect(zip(marks, marks.dropFirst()).allSatisfy { $0 < $1 })
        for (i, mark) in marks.enumerated() {
            #expect(KittyPlaceholder.index(of: mark) == UInt32(i))
        }
        #expect(KittyPlaceholder.index(of: 0x483) == 30)
        #expect(KittyPlaceholder.index(of: 0x1D242) == 294)
        #expect(KittyPlaceholder.index(of: 0x306) == nil)
    }
}
