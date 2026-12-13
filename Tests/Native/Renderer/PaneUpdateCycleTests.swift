import AppKit
import MisttyGPU
import Testing
@testable import Mistty

struct PaneUpdateCycleTests {
    @Test nonisolated func renderCommandsKeepTheSuffixAfterRejectionAndDeferNewArrivals() {
        let queue = PaneMailbox()
        for i in 0..<MailboxLimits.capacity { #expect(queue.push(.focus(i.isMultiple(of: 3)), wait: false)) }
        #expect(!queue.push(.blink, wait: false))
        var seen = [Bool]()
        func accept(_ command: PaneCommand) -> Bool {
            guard case let .focus(value) = command else { return false }
            seen.append(value)
            return true
        }
        let more = queue.drain(accept)
        #expect(more && seen.count == MailboxLimits.batchSize)
        let retry = queue.drain { command in
            _ = accept(command)
            return false
        }
        #expect(retry && seen.count == MailboxLimits.batchSize + 1)
        let added = queue.drain { command in
            if seen.count == MailboxLimits.batchSize + 1 { #expect(queue.push(.blink)) }
            return accept(command)
        }
        #expect(added && queue.pending == 1)
        #expect(seen == (0..<MailboxLimits.capacity).map { $0.isMultiple(of: 3) })
        var blink = false
        let finished = queue.drain { command in
            if case .blink = command { blink = true }
            return true
        }
        #expect(blink && !finished)
        queue.close()
        #expect(!queue.push(.visible(true)))
    }

    @Test nonisolated func paneSearchReplacesMatchesAndSelectionTogetherWithoutBorrowingTheProducer() throws {
        let results = PaneSearchResults()
        var chunks = [SearchPaintChunk(node: 0, serial: 7, start: 8, end: 9, left: 80, right: 4, last: false),
                      SearchPaintChunk(node: 0, serial: 8, start: 0, end: 1, left: 80, right: 4, last: true)]
        results.publish(.init(matches: chunks, selected: []))
        results.publish(.init(matches: chunks, selected: chunks))
        chunks[1].serial = 99
        let snapshot = try #require(results.take())
        #expect(snapshot.matches.count == 2 && snapshot.selected.count == 2)
        #expect(snapshot.matches[1].serial == 8 && snapshot.selected[1].serial == 8)
        #expect(!snapshot.matches[0].last && snapshot.matches[1].last)
        #expect(results.take() == nil)
        results.publish(.init())
        let clear = try #require(results.take())
        #expect(clear.matches.isEmpty && clear.selected.isEmpty)
    }

    @Test @MainActor func queuedFontTransfersReleaseExactlyTheSupersededGridsOnShutdown() async throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        var config = TerminalRuntime.SurfaceConfiguration()
        config.command = "/bin/cat"
        let pane = TerminalRuntime.SurfaceView(app, baseConfig: config)
        do {
            let surface = try #require(pane.surfaceModel)
            let context = surface.callbackContext
            let queue = try #require(context.sessionGrid?.mailbox)
            context.workers?.renderer.stopAndJoin()
            let original = app.fontRegistry.count
            #expect(surface.changeFontSize(by: 2))
            #expect(surface.changeFontSize(by: 2))
            #expect(queue.pending >= 2)
            #expect(app.fontRegistry.count == original + 2)
            queue.discard()
            #expect(queue.pending == 0)
            // The stopped scene and the host still need their own grids.
            #expect(app.fontRegistry.count == original + 1)
            pane.releaseSession()
        }
        await Task.yield()
        #expect(app.fontRegistry.count == 0)
    }

    @Test nonisolated func failedRowPreservesPublishedPixelsAndRetriesOnlyTheDirtyRow() throws {
        let rows = TerminalCellRows()
        var dirty = [true, true]
        var uniforms = MisttyGPUUniforms()
        try dirty.withUnsafeMutableBufferPointer { flags in
            try withUnsafeMutablePointer(to: &uniforms) { storage in
                var batch = CellBatch()
                batch.rows = 2
                batch.columns = 8
                batch.dirty = flags.baseAddress
                batch.uniforms = storage
                #expect(rows.rebuild(batch) { y, _ in
                    rows.background(y)![0] = UInt32(y) + 1
                    return true
                } == 1)
                let prior = try #require(rows.background(1))
                #expect(prior.pointee == 2)
                flags[1] = true
                #expect(rows.rebuild(batch) { y, _ in
                    rows.background(y)![0] = 99
                    return false
                } == 0)
                #expect(!flags[0] && flags[1])
                #expect(rows.background(1)?.pointee == 2)
                #expect(rows.rebuild(batch) { y, _ in
                    rows.background(y)![0] = 12
                    return y == 1
                } == 1)
                #expect(!flags[0] && !flags[1])
                #expect(rows.background(0)?.pointee == 1)
                #expect(rows.background(1)?.pointee == 12)
            }
        }
    }

    @Test(.enabled(if: try MisttyGPUTestSupport.metal4Available(), "Requires a Metal 4 GPU"))
    @MainActor func offscreenPaneRendersPTYTextPreeditAndFontReplacement() async throws {
        let config = try TemporaryConfig("cursor-effect = false\ncursor-style-blink = false\nshell-integration = none")
        let app = TerminalRuntime.App(configPath: config.temporaryFile.path)
        var base = TerminalRuntime.SurfaceConfiguration()
        base.command = "/bin/cat"
        let pane = TerminalRuntime.SurfaceView(app, baseConfig: base)
        defer { pane.releaseSession() }
        let surface = try #require(pane.surfaceModel)
        let drawing = try #require(surface.callbackContext.presentation.drawing)
        surface.setSize(width: 640, height: 320)
        surface.setVisible(true)
        let channel = drawing.updates.channel
        try await NativeTestWait.until("offscreen viewport committed", timeout: .seconds(5), polling: .milliseconds(5),
            diagnostics: { NativeTestWait.surfaceState(surface) }, {
                channel.read { channel.window.pointee.screen.width == 640 && channel.window.pointee.screen.height == 320 }
            })
        // A PTY read can end between the search term and the trailing emoji.
        // Capture the baseline only after the complete echo has reached the grid.
        let text = "frame-中文🙂"
        #expect(surface.sendKeyEvent(.init(keyCode: 0, action: .press, text: text)))
        try await NativeTestWait.until("offscreen terminal ready", timeout: .seconds(5), polling: .milliseconds(5),
            diagnostics: { NativeTestWait.surfaceState(surface) }, {
                surface.readContents(viewport: false).contains(text) &&
                surface.callbackContext.presentation.current.width == 640 && drawing.updates.channel.mailbox.pending == 0
            })
        func capture() throws -> Data {
            var prepared = false
            drawing.updates.withUpdate(sequence: 0) {
                _ = drawing.updates.takeSearch()
                prepared = drawing.updates.prepare()
            }
            #expect(prepared)
            let image = try #require(surface.copySnapshot())
            #expect(image.width == 640 && image.height == 320)
            return try #require(image.dataProvider?.data) as Data
        }
        let initial = try capture()
        pane.searchState = TerminalRuntime.SearchState(from: .init(needle: nil), pasteboard: .withUniqueName())
        #expect(surface.search("frame-中文"))
        try await NativeTestWait.until("offscreen search painted", timeout: .seconds(5), polling: .milliseconds(5),
            diagnostics: { NativeTestWait.surfaceState(surface) }, { (pane.searchState?.total ?? 0) > 0 })
        let highlighted = try capture()
        #expect(initial != highlighted)
        #expect(surface.endSearch())
        #expect(surface.readContents(viewport: false).contains(text))
        let cleared = try capture()
        #expect(initial == cleared)
        surface.setPreedit("拼音")
        let composed = try capture()
        #expect(initial != composed)
        surface.setPreedit(nil)
        #expect(surface.changeFontSize(by: 4))
        try await NativeTestWait.until("offscreen font adopted", timeout: .seconds(5), polling: .milliseconds(5),
            diagnostics: { "pending=\(drawing.updates.channel.mailbox.pending)" }, { drawing.updates.channel.mailbox.pending == 0 })
        let resized = try capture()
        #expect(initial != resized)
        #expect(surface.renderRevision == 0)
    }

    @Test nonisolated func playbackRetainsItsOriginAcrossIdleFrames() {
        var clock = PanePlayback()
        #expect(clock.remaining(at: 0) == nil)
        let first = clock.sample(at: 800_000)
        #expect(first == 0)
        clock.pending = true
        clock.deadline_ms = 2
        #expect(clock.remaining(at: 1_799_999) == 2)
        #expect(clock.remaining(at: 1_800_000) == 1)
        #expect(clock.remaining(at: 4_000_000) == 0)
        clock.pending = false
        #expect(clock.remaining(at: 5_000_000) == nil)
        let resumed = clock.sample(at: 5_000_000)
        #expect(resumed == 4)
    }

    @Test @MainActor func pendingMailboxCanSampleHistoryAfterHostCallbacksAreCleared() {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        var checked = false
        app.onTerminalGridForTesting = { storage in
            var host = SessionHost()
            withUnsafeMutablePointer(to: &host) { host in
                let channel = storage.channel
                let cycle = PaneUpdateCycle(host: host, scene: nil, channel: channel,
                    worker: TerminalRenderWorker(), trace: nil, compression: true)
                #expect(cycle.compressionDelay(step: false, scheduled: true) == 250)
                #expect(cycle.compressionDelay(step: false, scheduled: true) == 0)
                channel.read {
                    #expect(cycle.compressionDelay(step: true, scheduled: true) == 250)
                    #expect(cycle.compressionDelay(step: false, scheduled: true) == 0)
                    #expect(cycle.compressionDelay(step: false, scheduled: false) == 250)
                }
                // An incremental pass always schedules one final verification.
                #expect(cycle.compressionDelay(step: true, scheduled: true) == 1)
                #expect(cycle.compressionDelay(step: true, scheduled: true) == 0)
                cycle.setCompression(false)
                cycle.setCompression(true)
                #expect(cycle.compressionDelay(step: false, scheduled: false) == 250)
                checked = true
            }
        }
        var config = TerminalRuntime.SurfaceConfiguration()
        config.command = "/bin/cat"
        let view = TerminalRuntime.SurfaceView(app, baseConfig: config)
        #expect(view.surfaceModel != nil && checked)
    }
}
