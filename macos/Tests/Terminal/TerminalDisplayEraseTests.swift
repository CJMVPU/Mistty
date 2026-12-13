import Testing
@testable import Ghostty

struct TerminalDisplayEraseTests {
    private nonisolated final class Screen: DisplayEraseScreen {
        var events: [String] = []
        var cleared: Range<UInt16>?
        func begin(full: Bool) { events.append(full ? "full" : "partial") }
        func lastRowIsPrompt() -> Bool { events.append("check prompt"); return true }
        func scroll() -> Bool { events.append("scroll"); return false }
        func eraseLine(left: Bool) { events.append(left ? "left" : "right") }
        func eraseRows(_ range: Range<UInt16>) { events.append("rows"); cleared = range }
        func finish() { events.append("finish") }
        func eraseHistory() { events.append("history") }
    }

    @Test(arguments: [true, false])
    nonisolated func failedScrollClearFallsBackToCompleteErase(primary: Bool) {
        let screen = Screen()
        let dirty = TerminalDisplayErase.scrollComplete.apply(to: screen, cursorRow: 1, rows: 4, primary: primary)
        var expected = ["full", "scroll", "full"]
        if primary { expected += ["check prompt", "scroll"] }
        #expect(screen.events == expected + ["rows", "finish"])
        #expect(screen.cleared == 0..<4)
        #expect(dirty)
    }
}
