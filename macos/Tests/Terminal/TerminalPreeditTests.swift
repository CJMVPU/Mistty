import GhosttyKit
import Testing
@testable import Ghostty

struct TerminalPreeditTests {
    @Test func visibleCellsAndUTF16CaretsShareTheSameSuffix() throws {
        let composition = try #require(TerminalPreedit("中🙂e\u{301}"))
        #expect(composition.width == 5)
        #expect(composition.utf16Length == 5)
        #expect((0...6).map { composition.caret(at: $0, start: 2, last: 9) } == [2, 4, 4, 6, 7, 7, 2])
        let shifted = composition.layout(start: 9, last: 9)
        #expect(shifted.start == 7 && shifted.end == 9)
        #expect(UnsafeBufferPointer(start: shifted.cells, count: shifted.count).map(\.codepoint) == [0x1f642, 0x65])
        #expect(composition.caret(at: 0, start: 9, last: 9) == 7)
        #expect(composition.caret(at: 5, start: 9, last: 9) == 10)
        let one = try #require(TerminalPreedit("가"))
        #expect(one.layout(start: 2, last: 9).end == 3)
        #expect(one.layout(start: 9, last: 9).start == 8)
        #expect(TerminalPreedit("\u{301}\u{200d}") == nil)
    }

    @Test func oneColumnGridAndMaximumWidthGridKeepEveryGlyphOriginInBounds() throws {
        let text = try #require(TerminalPreedit("A中Z"))
        let tiny = text.layout(start: 0, last: 0)
        #expect(tiny.start == 0 && tiny.end == 0 && tiny.count == 1)
        #expect(tiny.cells?.pointee.codepoint == 0x4e2d)
        let wide = try #require(TerminalPreedit("中"))
        let lone = wide.layout(start: 0, last: 0)
        #expect(lone.count == 1 && lone.start == 0 && lone.end == 0)
        let long = try #require(TerminalPreedit(String(repeating: "中", count: 40_000)))
        let layout = long.layout(start: 0, last: 65_534)
        #expect(layout.count == 32_768 && layout.start == 0 && layout.end == 65_534)
        #expect(long.caret(at: 40_000, start: 0, last: 65_534) == 65_535)
    }

    @Test nonisolated func replacingMarkedTextRetainsTheIncomingFrameAndClearsSelectionInOrder() throws {
        final class State {
            let slot = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: 1)
            init() { slot.initialize(to: nil) }
            deinit {
                slot.deinitialize(count: 1)
                slot.deallocate()
            }
            var previous: [UnsafeMutableRawPointer?] = []
        }
        let state = State()
        let clear = { state.previous.append(state.slot.pointee) }
        var text = TerminalPreedit("中文")
        weak let retained = text
        let pointer = try #require(text.map { Unmanaged.passUnretained($0).toOpaque() })
        replaceTerminalPreedit(state.slot, pointer, true, true, clear: clear)
        text = nil
        #expect(retained != nil)
        replaceTerminalPreedit(state.slot, pointer, true, false, clear: clear)
        replaceTerminalPreedit(state.slot, nil, false, true, clear: clear)
        #expect(retained == nil)
        replaceTerminalPreedit(state.slot, nil, false, true, clear: clear)
        #expect(state.previous == [nil, pointer])
    }

}
