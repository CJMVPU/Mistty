import Darwin
import Dispatch
import Foundation
import Synchronization
import Testing
@testable import Ghostty

struct TerminalRenderWorkerTests {
    private nonisolated final class Probe: Sendable {
        let worker = TerminalRenderWorker()
        let received = DispatchSemaphore(value: 0)
        let compressed = DispatchSemaphore(value: 0)
        let timer = DispatchSemaphore(value: 0)
        let state = Mutex(State())
        let keepWaking: Bool

        struct State {
            var start = 0, finish = 0, mailbox = 0, steps = 0
            var main = false
            var stack = 0
            var timerBits: UInt8 = 0
        }

        init(keepWaking: Bool = false) { self.keepWaking = keepWaking }

        func start() -> Int32 {
            worker.start(context: Unmanaged.passUnretained(self).toOpaque()) { context, event, bits in
                Unmanaged<Probe>.fromOpaque(context).takeUnretainedValue().consume(event, bits)
            }
        }

        func consume(_ event: UInt8, _ bits: UInt8) -> UInt16 {
            switch TerminalRenderWorker.Event(rawValue: event)! {
            case .start:
                // Production starts visible and focused before consuming its first wake.
                #expect(TerminalRenderWorker.setPriority(visible: true, focused: true) == 0)
                state.withLock {
                    $0.start += 1
                    $0.main = Thread.isMainThread
                    $0.stack = pthread_get_stacksize_np(pthread_self())
                }
            case .finish: state.withLock { $0.finish += 1 }
            case .mailbox:
                let beforeStep = state.withLock { $0.mailbox += 1; return $0.steps == 0 }
                received.signal()
                if keepWaking && beforeStep {
                    worker.notify()
                    return bits == 0 ? 10 : 0
                }
            case .compress:
                let count = state.withLock { $0.steps += 1; return $0.steps }
                if count == 1 { return 1 }
                compressed.signal()
            case .timer:
                state.withLock { $0.timerBits = bits }
                timer.signal()
            }
            return 0
        }
    }

    @Test nonisolated func failedSpawnCanRetryAndConcurrentStopJoinsExactlyOnce() throws {
        let probe = Probe()
        let context = Unmanaged.passUnretained(probe).toOpaque()
        #expect(probe.worker.start(context: context, handler: { _, _, _ in 0 }, spawn: { _, _ in EAGAIN }) == EAGAIN)
        for _ in 0..<128 { probe.worker.notify() }
        try #require(probe.start() == 0)
        defer { probe.worker.stopAndJoin() }
        #expect(probe.start() == EALREADY)
        try #require(probe.received.wait(timeout: .now() + 2) == .success)
        DispatchQueue.concurrentPerform(iterations: 12) { _ in probe.worker.stopAndJoin() }
        let final = probe.state.withLock { $0 }
        #expect(final.start == 1 && final.finish == 1 && final.mailbox == 1)
        #expect(!final.main && final.stack >= 16 * 1024 * 1024)
        #expect(probe.start() == EALREADY)
    }

    @Test nonisolated func dueCompressionAndImageEventsSurviveSustainedMailboxWakes() throws {
        let probe = Probe(keepWaking: true)
        probe.worker.notify()
        try #require(probe.start() == 0)
        defer { probe.worker.stopAndJoin() }
        _ = probe.worker.scheduler.update(imageDelay: 8, blinking: false)
        try #require(probe.compressed.wait(timeout: .now() + 2) == .success)
        try #require(probe.timer.wait(timeout: .now() + 2) == .success)
        probe.worker.stopAndJoin()
        let final = probe.state.withLock { $0 }
        #expect(final.steps == 2 && final.mailbox > 1)
        #expect(final.timerBits & 1 != 0)
    }
}
