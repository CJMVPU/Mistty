import Foundation
import Testing
@testable import Mistty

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
        let channel = SessionGrid(grid)
        let box = AppEventMailbox()
        let events = SessionEvents(destination: box, sessionID: 42, cancellation: MailboxCancellation(), wake: {})
        channel.read {
            events.send(.bell, publication: channel)
            events.send(.mouseShape(.default), publication: channel)
            events.progress(.remove, percent: -1, publication: channel)
        }
        let message = AppEvent(sessionID: 42, content: .close)
        #expect(box.push(message, timeout: 0, cancellation: nil) == 4)
        var seen: [String] = []
        let remaining = box.drain { event in
            #expect(event.sessionID == 42)
            switch event.content {
            case .mouseShape(let shape) where shape == .default: seen.append("shape")
            case .progress(let report) where report.state == .remove: seen.append("progress")
            case .bell: seen.append("bell")
            case .close: seen.append("close")
            default: Issue.record("Unexpected event")
            }
            return true
        }
        #expect(!remaining)
        #expect(seen == ["bell", "shape", "progress", "close"])
    }

    @Test func appMailboxHonorsCancellationBudgetAndQuitBarrier() {
        let box = AppEventMailbox()
        let cancelled = MailboxCancellation()
        box.cancel(cancelled)
        var message = AppEvent(sessionID: 0, content: .quit)
        #expect(box.push(message, timeout: 0, cancellation: cancelled) == 0)
        #expect(box.push(message, timeout: 0, cancellation: nil) == 1)
        message = AppEvent(sessionID: 0, content: .newWindow)
        for index in 1..<64 {
            #expect(box.push(message, timeout: 0, cancellation: nil) == index + 1)
        }
        #expect(box.push(message, timeout: 1_000_000, cancellation: nil) == 0)
        var dispatched = 0
        func drain() -> Bool {
            box.drain { event in
                dispatched += 1
                if case .quit = event.content { return false }
                return true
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
        func message(_ notice: SessionNotice) -> AppEvent {
            .init(sessionID: 42, content: .notice(notice))
        }
        do {
            let first = SessionNotice(.commandStarted)
            accepted = first
            #expect(box?.push(message(first), timeout: 0, cancellation: nil) == 1)
            let second = SessionNotice(.commandEnded(0))
            rejected = second
            let cancelled = MailboxCancellation(cancelled: true)
            let event = message(second)
            #expect(box?.push(event, timeout: 0, cancellation: cancelled) == 0)
        }
        #expect(accepted != nil && rejected == nil)
        box = nil
        #expect(accepted == nil)
    }

    @Test func nativePaletteMatchesConfigurationForEveryIndex() {
        let native = TerminalGridResources.shared
        let expected = ConfigurationPalette.defaults
        #expect(UnsafeBufferPointer(start: native.builtIn, count: 256).elementsEqual(expected))
        #expect(native.screen.image_policy.file && native.screen.image_policy.shared_memory)
    }

    @Test func fontGridRegistrySharesRealRastersAcrossEquivalentPlans() throws {
        let grids = FontGridRegistry()
        let config = TerminalRuntime.Config(at: "/dev/null")
        let source = try #require(config.withSessionSource { _, _, _, plan in plan })
        let size = RasterFontSize(points: 14, xdpi: 144, ydpi: 144)
        do {
            let first = try #require(grids.acquire(source, size: size))
            let second = try #require(grids.acquire(source.forGrid(), size: size))
            #expect(first === second)
            do {
                let larger = try #require(grids.acquire(source, size: .init(points: 18, xdpi: 144, ydpi: 144)))
                #expect(first !== larger && first.cell.height < larger.cell.height)
                #expect(grids.count == 2)
            }
            withExtendedLifetime(second) { #expect(grids.count == 1) }
        }
        #expect(grids.count == 0)
    }

    @Test func fontGridRecoversFromFailedConstructionAndSerializesConcurrentReferences() throws {
        let grids = FontGridRegistry()
        let config = TerminalRuntime.Config(at: "/dev/null")
        nonisolated(unsafe) let source = try #require(config.withSessionSource { _, _, _, plan in plan })
        let size = RasterFontSize(points: 14, xdpi: 72, ydpi: 72)
        let missing = FontGridPlan(settings: source.settings)
        #expect(grids.acquire(missing, size: size) == nil && grids.count == 0)
        let first = try #require(grids.acquire(source, size: size))
        let firstID = ObjectIdentifier(first)
        DispatchQueue.concurrentPerform(iterations: 128) { _ in
            guard let lease = grids.acquire(source, size: size) else {
                Issue.record("concurrent font acquisition failed")
                return
            }
            #expect(ObjectIdentifier(lease) == firstID)
        }
        withExtendedLifetime(first) { #expect(grids.count == 1) }
    }

    @Test func queuedWakeupDoesNotRetainApp() async {
        var app: TerminalRuntime.App? = TerminalRuntime.App(configPath: "/dev/null")
        weak let releasedApp = app
        app?.requestTick()
        app = nil
        #expect(releasedApp == nil)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(releasedApp == nil)
    }

    @Test func backgroundWakeupReturnsToMainActor() async throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        #expect(app.readiness == .ready)
        try #require(app.isReady)

        await Task.detached { @Sendable in
            dispatchPrecondition(condition: .notOnQueue(.main))
            app.requestTick()
        }.value

        // Allow the coalesced tick to run on the main actor.
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(app.readiness == .ready)
    }
}
