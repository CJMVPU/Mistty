import Foundation
import GhosttyKit
import Testing
@testable import Ghostty

@MainActor
struct AppConcurrencyTests {
    @Test func wakeupGateCoalescesConcurrentProducersAndAllowsReentrantWork() async {
        let gate = AppWakeupGate()
        let scheduled = await withTaskGroup(of: Bool.self, returning: Int.self) { group in
            for _ in 0..<1_000 { group.addTask { gate.request() } }
            var count = 0
            for await accepted in group where accepted { count += 1 }
            return count
        }
        #expect(scheduled == 1)
        gate.beginTick()
        // A producer during draining must be able to schedule another tick.
        #expect(gate.request())
        #expect(!gate.request())
        gate.beginTick()
        #expect(gate.request())
    }

    @Test func promptStatusUsesTheFirstFieldAndLimitsTheExitCode() {
        for (input, expected) in [("", 0), ("21;aid=42", 21), ("-1", 1), ("+2_55", 255), ("256", 1),
                                  ("invalid", 0), ("2147483648", 0), ("-2147483648", 1)] {
            let status = Array(input.utf8).withUnsafeBufferPointer { TerminalPromptOption.status($0) }
            #expect(Int(status) == expected)
        }
    }

    @Test func nativeEventsCanPrecedeTheFirstSurfacePayload() throws {
        let grid = try #require(TerminalGrid())
        let channel = try #require(SessionGrid(grid))
        let box = AppEventMailbox()
        var cancellation = false
        withUnsafePointer(to: &cancellation) { flag in
            let events = SessionEvents(destination: box, sessionID: 42, cancellation: flag, wake: {})
            channel.read {
                events.send(GHOSTTY_APP_EVENT_BELL, publication: channel)
                events.send(GHOSTTY_APP_EVENT_MOUSE_SHAPE, shape: GHOSTTY_MOUSE_SHAPE_DEFAULT, publication: channel)
                events.send(GHOSTTY_APP_EVENT_PROGRESS, publication: channel)
            }
        }
        let message = ghostty_app_event_s(session_id: 42, kind: GHOSTTY_APP_EVENT_CLOSE, detail: .init())
        #expect(box.push(message, timeout: 0, cancellation: nil) == 4)
        var seen: [ghostty_app_event_kind_e] = []
        let remaining = box.drain { event in
            seen.append(event.kind)
            #expect(event.session_id == 42)
            switch event.kind {
            case GHOSTTY_APP_EVENT_MOUSE_SHAPE: #expect(event.detail.shape == GHOSTTY_MOUSE_SHAPE_DEFAULT)
            case GHOSTTY_APP_EVENT_PROGRESS: #expect(event.detail.progress.state == GHOSTTY_PROGRESS_STATE_REMOVE)
            default: break
            }
            return true
        }
        #expect(!remaining)
        #expect(seen == [GHOSTTY_APP_EVENT_BELL, GHOSTTY_APP_EVENT_MOUSE_SHAPE, GHOSTTY_APP_EVENT_PROGRESS, GHOSTTY_APP_EVENT_CLOSE])
    }

    @Test func appMailboxHonorsCancellationBudgetAndQuitBarrier() {
        let box = AppEventMailbox()
        let handle = Unmanaged.passUnretained(box).toOpaque()
        var cancelled = false
        cancelAppEvents(handle, &cancelled)
        var message = ghostty_app_event_s(session_id: 0, kind: GHOSTTY_APP_EVENT_QUIT, detail: .init())
        #expect(box.push(message, timeout: 0, cancellation: &cancelled) == 0)
        #expect(box.push(message, timeout: 0, cancellation: nil) == 1)
        message.kind = GHOSTTY_APP_EVENT_NEW_WINDOW
        for index in 1..<64 {
            #expect(box.push(message, timeout: 0, cancellation: nil) == index + 1)
        }
        #expect(box.push(message, timeout: 1_000_000, cancellation: nil) == 0)
        var dispatched = 0
        func drain() -> Bool {
            box.drain { event in
                dispatched += 1
                return event.kind != GHOSTTY_APP_EVENT_QUIT
            }
        }
        #expect(drain())
        #expect(dispatched == 1)
        #expect(drain())
        #expect(dispatched == 33)
        #expect(!drain())
        #expect(dispatched == 64)

        #expect(box.push(message, timeout: 0, cancellation: nil) == 1)
        let more = box.drain { _ in
            #expect(box.push(message, timeout: 0, cancellation: nil) == 1)
            let nested = box.drain { _ in
                Issue.record("A synchronous nested tick consumed a successor")
                return true
            }
            #expect(!nested)
            return true
        }
        #expect(more && box.pending == 1)
    }

    @Test func releasingAppMailboxDisposesOnlyAcceptedSurfacePayloadsOnce() {
        var box: AppEventMailbox? = AppEventMailbox()
        weak var accepted: SessionNotice?
        weak var rejected: SessionNotice?
        func message(_ notice: SessionNotice) -> ghostty_app_event_s {
            .init(session_id: 42, kind: GHOSTTY_APP_EVENT_NOTICE, detail: .init(notice: Unmanaged.passRetained(notice).toOpaque()))
        }
        do {
            let first = SessionNotice(.commandStarted)
            accepted = first
            #expect(box?.push(message(first), timeout: 0, cancellation: nil) == 1)
            let second = SessionNotice(.commandEnded(0))
            rejected = second
            var cancelled = true
            let event = message(second)
            #expect(box?.push(event, timeout: 0, cancellation: &cancelled) == 0)
            SessionNotice.release(event)
        }
        #expect(accepted != nil && rejected == nil)
        box = nil
        #expect(accepted == nil)
    }

    @Test func nativePaletteMatchesConfigurationForEveryIndex() {
        let native = TerminalGridResources.shared
        let expected = UnsafeBufferPointer(start: NativeOptions.shared.catalog.default_palette, count: 256)
        #expect(UnsafeBufferPointer(start: native.builtIn, count: 256).elementsEqual(expected))
        #expect(native.screen.allocator.vtable == nil && native.screen.io.vtable == nil)
        #expect(native.screen.image_policy.file && native.screen.image_policy.shared_memory)
    }

    @Test func fontGridRegistrySharesRealRastersAcrossEquivalentPlans() throws {
        let grids = FontGridRegistry()
        let config = Ghostty.Config(at: "/dev/null")
        let source = try #require(config.withSessionSource { _, _, _, plan in plan })
        let size = ghostty_pane_font_s(points: 14, xdpi: 144, ydpi: 144)
        let first = try #require(grids.acquire(source, size: size))
        let second = try #require(grids.acquire(source.forGrid(), size: size))
        let larger = try #require(grids.acquire(source, size: .init(points: 18, xdpi: 144, ydpi: 144)))
        #expect(first.key == second.key && first.grid == second.grid)
        #expect(first.key != larger.key && first.cell.height < larger.cell.height)
        grids.release(first.key)
        #expect(grids.count == 2)
        grids.release(larger.key)
        #expect(grids.count == 1)
        grids.release(second.key)
        #expect(grids.count == 0)
    }

    @Test func fontGridRecoversFromFailedConstructionAndSerializesConcurrentReferences() throws {
        let grids = FontGridRegistry()
        let config = Ghostty.Config(at: "/dev/null")
        nonisolated(unsafe) let source = try #require(config.withSessionSource { _, _, _, plan in plan })
        let size = ghostty_pane_font_s(points: 14, xdpi: 72, ydpi: 72)
        let missing = FontGridPlan(settings: source.settings)
        #expect(grids.acquire(missing, size: size) == nil && grids.count == 0)
        let first = try #require(grids.acquire(source, size: size))
        let firstID = UInt(bitPattern: first.key)
        DispatchQueue.concurrentPerform(iterations: 128) { _ in
            guard let lease = grids.acquire(source, size: size) else {
                Issue.record("concurrent font acquisition failed")
                return
            }
            #expect(UInt(bitPattern: lease.key) == firstID)
            grids.release(lease.key)
        }
        #expect(grids.count == 1)
        grids.release(first.key)
        #expect(grids.count == 0)
    }

    @Test func queuedWakeupDoesNotRetainApp() async {
        var app: Ghostty.App? = Ghostty.App(configPath: "/dev/null")
        weak let releasedApp = app
        Ghostty.App.wakeup(Unmanaged.passUnretained(app!).toOpaque())
        app = nil
        #expect(releasedApp == nil)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(releasedApp == nil)
    }

    @Test func backgroundWakeupReturnsToMainActor() async throws {
        let app = Ghostty.App(configPath: "/dev/null")
        #expect(app.readiness == .ready)
        _ = try #require(app.app)

        await Task.detached { @Sendable in
            dispatchPrecondition(condition: .notOnQueue(.main))
            Ghostty.App.wakeup(Unmanaged.passUnretained(app).toOpaque())
        }.value

        // Drain the tick queued by wakeup before releasing its unretained C userdata.
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(app.readiness == .ready)
    }
}
