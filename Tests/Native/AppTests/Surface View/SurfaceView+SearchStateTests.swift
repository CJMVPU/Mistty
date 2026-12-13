import AppKit
import Testing
@testable import Mistty

@MainActor struct SurfaceView_SearchStateTests {
    typealias SearchState = TerminalRuntime.SearchState
    typealias StartSearch = TerminalRuntime.Action.StartSearch

    /// A unique pasteboard for each test case prevents flakiness.
    let pasteboard = NSPasteboard.withUniqueName()

    init() {
        pasteboard.setString("pb", forType: .string)
    }

    @Test func init_withNilNeedle_readsPasteboardNeedle() {
        let sut = SearchState(
            from: StartSearch(needle: nil),
            pasteboard: pasteboard
        )
        #expect(sut.needle.text == "pb")
    }

    @Test func init_withEmptyNeedle_readsPasteboardNeedle() {
        let sut = SearchState(
            from: StartSearch(needle: ""),
            pasteboard: pasteboard
        )
        #expect(sut.needle.text == "pb")
    }

    @Test func init_withNeedle_setsNeedle() {
        let sut = SearchState(
            from: StartSearch(needle: "start"),
            pasteboard: pasteboard
        )
        #expect(sut.needle.text == "start")
    }

    @Test func init_withNeedle_writesPasteboard() {
        _ = SearchState(
            from: StartSearch(needle: "start"),
            pasteboard: pasteboard
        )
        #expect(pasteboard.string(forType: .string) == "start")
    }

    @Test func writePasteboardNeedle_writesPasteboard() {
        let sut = SearchState(
            from: StartSearch(needle: nil),
            pasteboard: pasteboard
        )
        sut.setNeedle("sut")
        sut.writePasteboardNeedle()
        #expect(pasteboard.string(forType: .string) == "sut")
    }

    @Test func setNeedle_clearsNeedleSelection() {
        let sut = SearchState(
            from: StartSearch(needle: nil),
            pasteboard: pasteboard
        )
        sut.needle.selection = sut.needle.text.startIndex..<sut.needle.text.endIndex

        sut.setNeedle("x")

        #expect(sut.needle.text == "x")
        #expect(sut.needle.selection == nil)
    }

    @Test func readPasteboardNeedle_whenPasteboardNeedleIsNil() {
        let sut = SearchState(
            from: StartSearch(needle: nil),
            pasteboard: pasteboard
        )
        pasteboard.clearContents()
        sut.setNeedle("sut")
        sut.readPasteboardNeedle()
        #expect(sut.needle.text == "sut")
    }

    @Test func readPasteboardNeedle_whenPasteboardNeedleIsValid() {
        let sut = SearchState(
            from: StartSearch(needle: nil),
            pasteboard: pasteboard
        )
        sut.setNeedle("sut")
        sut.readPasteboardNeedle()
        #expect(sut.needle.text == "pb")
    }

    @Test func readPasteboardNeedle_setsNeedleSelectionRange() {
        let sut = SearchState(
            from: StartSearch(needle: nil),
            pasteboard: pasteboard
        )
        sut.setNeedle("sut")
        sut.readPasteboardNeedle()

        let expected = "pb".startIndex..<"pb".endIndex
        #expect(sut.needle.selection == expected)
    }
}

extension SurfaceView_SearchStateTests {
    @Test func disappearingOverlayDoesNotClearItsReplacementFocus() {
        let state = SearchState(from: StartSearch(needle: nil), pasteboard: pasteboard)
        let oldOwner = UUID()
        let newOwner = UUID()
        var focused: [UUID] = []
        state.attachFocusRequest(owner: oldOwner) { focused.append(oldOwner) }
        state.attachFocusRequest(owner: newOwner) { focused.append(newOwner) }
        state.detachFocusRequest(owner: oldOwner)
        state.requestFocus()
        #expect(focused == [newOwner])
        state.detachFocusRequest(owner: newOwner)
        state.requestFocus()
        #expect(focused == [newOwner])
    }

    @Test func selectionChangesDoNotRepeatSearch() {
        let state = SearchState(from: StartSearch(needle: nil), pasteboard: pasteboard)
        state.setNeedle("terminal")
        var calls: [String] = []
        state.startSearching { calls.append($0) }
        state.needle.selection = state.needle.text.startIndex..<state.needle.text.endIndex
        #expect(calls == ["terminal"])
        state.setNeedle("")
        #expect(calls == ["terminal", ""])
        state.stopSearching()
        state.setNeedle("ignored")
        #expect(calls == ["terminal", ""])
    }

    @Test func replacingSearchCancelsDelayedNeedle() async throws {
        let state = SearchState(from: StartSearch(needle: nil), pasteboard: pasteboard)
        var calls: [String] = []
        state.setNeedle("a")
        state.startSearching { calls.append($0) }
        state.setNeedle("complete")
        #expect(calls == ["complete"])
        // Exercise the real debounce deadline: the obsolete short query must
        // never fire after the newer immediate query.
        try await Task.sleep(for: .milliseconds(350))
        #expect(calls == ["complete"])
        state.setNeedle("b")
        state.stopSearching()
        try await Task.sleep(for: .milliseconds(350))
        #expect(calls == ["complete"])
    }

    @Test func delayedSearchDoesNotRetainModel() async throws {
        var state: SearchState? = SearchState(from: StartSearch(needle: nil), pasteboard: pasteboard)
        weak let weakState = state
        var calls: [String] = []
        state?.setNeedle("a")
        state?.startSearching { calls.append($0) }
        state = nil
        #expect(weakState == nil)
        try await Task.sleep(for: .milliseconds(350))
        #expect(calls.isEmpty)
    }

    @Test func pendingCloseAndResultsDoNotAffectReopenedSearch() async throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        var config = TerminalRuntime.SurfaceConfiguration()
        config.command = "/bin/cat"
        config.workingDirectory = FileManager.default.temporaryDirectory.path
        let view = TerminalRuntime.SurfaceView(app, baseConfig: config)
        let old = SearchState(from: StartSearch(needle: nil), pasteboard: pasteboard)
        old.setNeedle("old query")
        view.searchState = old
        view.receiveSearchTotal(99)
        view.receiveSearchSelected(98)
        view.receiveEndSearch()
        view.receiveStartSearch(StartSearch(needle: "new query"))
        try await NativeTestWait.until("replacement search", timeout: .seconds(2), polling: .milliseconds(5),
                                      diagnostics: { view.searchState?.needle.text ?? "closed" }, {
            view.searchState?.needle.text == "new query"
        })
        #expect(view.searchState !== old)
        #expect(old.total == nil && old.selected == nil)
        #expect(view.searchState?.total != 99 && view.searchState?.selected != 98)
        view.receiveEndSearch()
        try await NativeTestWait.until("applied search close", timeout: .seconds(2), polling: .milliseconds(5),
                                      diagnostics: { view.searchState?.needle.text ?? "closed" }, { view.searchState == nil })
    }

    @Test func resultsImmediatelyFollowingStartReachReservedSearchIdentity() async {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        var config = TerminalRuntime.SurfaceConfiguration()
        config.command = "/bin/cat"
        config.workingDirectory = FileManager.default.temporaryDirectory.path
        let view = TerminalRuntime.SurfaceView(app, baseConfig: config)
        // This test delivers native UI callbacks explicitly; prevent real core
        // results from competing with its synthetic total and selected values.
        view.releaseSession()
        view.receiveStartSearch(StartSearch(needle: "new query"))
        view.receiveSearchTotal(7)
        view.receiveSearchSelected(3)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async {
                #expect(view.searchState?.needle.text == "new query")
                #expect(view.searchState?.total == 7)
                #expect(view.searchState?.selected == 3)
                continuation.resume()
            }
        }
    }
}
