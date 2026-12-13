import Dispatch
import Synchronization
import Testing
@testable import Mistty

struct SessionWorkerTests {
    @Test func writeCommandsKeepTheirBytesOnBothSidesOfTheInlineLimit() throws {
        for count in [1, 37, 38, 39, 64, 65, 4096] {
            let expected = (0..<count).map { UInt8(truncatingIfNeeded: $0) }
            let command = try #require(SessionIOCommand.write(count: count) { buffer in
                expected.withUnsafeBufferPointer { buffer.initialize(from: $0.baseAddress!, count: count) }
            })
            #expect(command.byteCost == UInt(count))
            switch command {
            case .writeSmall(let bytes, let length):
                #expect(count <= 38)
                #expect(withUnsafeBytes(of: bytes) { Array($0.prefix(Int(length))) } == expected)
            case .writeBuffer(let buffer):
                #expect(count > 38)
                #expect(Array(UnsafeBufferPointer(start: buffer.bytes, count: buffer.count)) == expected)
            default: Issue.record("Expected an owned write")
            }
        }
        #expect(SessionIOCommand.resize(.init()).byteCost == 0)
    }

    @Test func firstFaultOutlivesDeliveryAndClosesAFullMailbox() throws {
        let worker = SessionWorker()
        try #require(worker.prepareMailbox())
        let mailbox = try #require(worker.mailbox)
        for _ in 0..<MailboxLimits.capacity { #expect(mailbox.push(.report(.appearance(force: false)), wait: false)) }
        worker.publishFailure(.init(errorCode: "PtyReadFailed"))
        #expect(mailbox.isClosed && worker.failed)
        let first = worker.takeNotices().failure
        #expect(first?.errorCode == "PtyReadFailed" && first?.kind == .ioFailed)
        worker.publishFailure(.init(errorCode: "InputFailed"))
        #expect(worker.takeNotices().failure == nil && worker.failed)
        worker.stopAndJoin()
    }

    private nonisolated final class Timers: @unchecked Sendable {
        let worker: SessionWorker
        let resized = DispatchSemaphore(value: 0)
        let reset = DispatchSemaphore(value: 0)
        let elapsed = Mutex<UInt64>(0)
        let stops = Mutex(0)
        private var start: UInt64 = 0

        init(_ worker: SessionWorker) { self.worker = worker }

        func handle(_ event: SessionWorker.Event?) {
            switch event {
            case .start:
                start = DispatchTime.now().uptimeNanoseconds
                worker.schedule(.resize, milliseconds: 10, reset: false)
                worker.schedule(.resize, milliseconds: 5_000, reset: false)
                worker.schedule(.synchronizedOutput, milliseconds: 5, reset: true)
                worker.schedule(.synchronizedOutput, milliseconds: 150, reset: true)
                worker.schedule(.childExit, milliseconds: 5_000, reset: false)
            case .resize: resized.signal()
            case .synchronizedOutput:
                elapsed.withLock { $0 = DispatchTime.now().uptimeNanoseconds - start }
                reset.signal()
            case .childExit: Issue.record("Cancelled child exit timer fired")
            case .stop: stops.withLock { $0 += 1 }
            default: break
            }
        }
    }

    private nonisolated final class Starts: Sendable {
        let accepted = Mutex(0)
        let entered = Mutex(0)
        let stopped = Mutex(0)

        func start(_ worker: SessionWorker) {
            let accepted = worker.start { [counts = self] event in
                switch event {
                case .start: counts.entered.withLock { $0 += 1 }
                case .stop: counts.stopped.withLock { $0 += 1 }
                default: break
                }
            }
            if accepted { self.accepted.withLock { $0 += 1 } }
        }
    }

    @Test func concurrentStartAndCloseDeliverOneLifetime() throws {
        let worker = SessionWorker()
        try #require(worker.prepareMailbox())
        let calls = Starts()
        DispatchQueue.concurrentPerform(iterations: 16) { _ in calls.start(worker) }
        DispatchQueue.concurrentPerform(iterations: 16) { _ in worker.stopAndJoin() }
        calls.start(worker)
        #expect(calls.accepted.withLock { $0 } == 1)
        #expect(calls.entered.withLock { $0 } == 1)
        #expect(calls.stopped.withLock { $0 } == 1)

        let idle = SessionWorker()
        try #require(idle.prepareMailbox())
        idle.stopAndJoin()
        calls.start(idle)
        #expect(calls.accepted.withLock { $0 } == 1)
    }

    @Test func resizeKeepsFirstDeadlineWhileSynchronizedOutputRestartsItsTimeout() throws {
        let worker = SessionWorker()
        try #require(worker.prepareMailbox())
        let timers = Timers(worker)
        worker.start { event in
            timers.handle(event)
        }
        defer { worker.stopAndJoin(); withExtendedLifetime(timers) {} }
        try #require(timers.resized.wait(timeout: .now() + 2) == .success)
        try #require(timers.reset.wait(timeout: .now() + 2) == .success)
        #expect(timers.elapsed.withLock { $0 >= 150_000_000 })
        worker.stopAndJoin()
        worker.stopAndJoin()
        #expect(timers.stops.withLock { $0 == 1 })
    }
}
