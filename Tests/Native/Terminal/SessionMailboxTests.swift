import Darwin
import Dispatch
import Synchronization
import Testing
@testable import Mistty

struct SessionMailboxTests {
    @Test nonisolated func fullQueueWaitHandsGridToPendingReaderAndReacquiresIt() {
        let lock = SessionGridLock()
        let finished = DispatchSemaphore(value: 0)
        lock.acquire()
        DispatchQueue.global().async {
            lock.acquire(demand: true)
            lock.release(demand: true)
            finished.signal()
        }
        let deadline = ContinuousClock.now + .seconds(2)
        while !lock.requested && ContinuousClock.now < deadline { usleep(100) }
        #expect(lock.requested)
        let result = lock.unlocked { finished.wait(timeout: .now() + 2) }
        #expect(result == .success)
        #expect(!lock.requested)
        #expect(lock.tryRead { true } == nil)
        lock.release()
        #expect(lock.tryRead { true } == true)
    }

    @Test func closingUnstartedFullCommandQueueReleasesEveryPayloadOnce() throws {
        let grid = CommandGrid()
        let worker = SessionWorker()
        #expect(worker.prepareCommands(grid: grid))
        let box = try #require(worker.mailbox)
        var references: [@Sendable () -> Bool] = []
        for _ in 0..<(MailboxLimits.capacity / 2) {
            let settings = SessionIOConfiguration(.init(), dark: true)
            references.append { [weak settings] in settings != nil }
            #expect(worker.enqueueConfiguration(settings))
            #expect(worker.enqueueWrite(count: 128) { $0.initialize(repeating: 42, count: 128) })
        }
        #expect(references.allSatisfy { $0() })
        worker.stopAndJoin()
        worker.stopAndJoin()
        #expect(box.pending == 0)
        #expect(references.allSatisfy { !$0() })
        weak var rejected: SessionIOConfiguration?
        do {
            let settings = SessionIOConfiguration(.init(), dark: false)
            rejected = settings
            #expect(!worker.enqueueConfiguration(settings))
        }
        #expect(rejected == nil)
    }

    @Test func reloadOwnsEnquiryAndPaletteAfterSourceMutation() {
        var defaults = SessionDefaults()
        defaults.grid.palette = Array(repeating: 0x030201, count: 256)
        defaults.enquiry = Array("before".utf8)
        defaults.clipboard_write_limit = -1
        let settings = SessionIOConfiguration(defaults, dark: true)
        defaults.grid.palette?[8] = 42
        defaults.enquiry[0] = 0
        #expect(settings.grid.palette?[8] == 0x030201)
        #expect(settings.enquiry == Array("before".utf8))
        #expect(settings.clipboardLimit == Int.max)
    }

    @Test func wrappedBatchKeepsFIFOAndLeavesMessagesAfterTheByteBudget() throws {
        let box = try #require(SessionMailbox<Int>())
        func push(_ value: Int, cost: UInt = 0) -> Bool {
            box.push(value, cost: cost, wait: false)
        }
        func take(_ limit: Int) -> [Int] {
            box.withBatch(limit: limit) { Array($0) }
        }
        for value in 0..<60 { #expect(push(value)) }
        #expect(take(64) == Array(0..<32))
        #expect(take(20) == Array(32..<52))
        for value in 60..<93 { #expect(push(value, cost: value == 70 ? .max : 0)) }
        #expect(take(64) == Array(52...70))
        #expect(take(64) == Array(71..<93))
        #expect(take(1).isEmpty)
        #expect(push(1, cost: UInt(MailboxLimits.byteBudget - 1)))
        #expect(push(2, cost: 1))
        #expect(push(3))
        #expect(take(32) == [1, 2])
        #expect(take(32) == [3])
    }

    @Test func cancellingOneBlockedProducerPreservesTheOtherWaiter() async throws {
        let box = try #require(SessionMailbox<Int>())
        defer { box.close() }
        for value in 0..<MailboxLimits.capacity {
            #expect(box.push(value, wait: false))
        }
        let scope = MailboxCancelScope()
        let accepted = Mutex<[Int: Int]>([:])
        for index in 0..<2 {
            DispatchQueue.global().async {
                let result = box.pushCount(index, cost: 0, timeout: .max, cancellation: index == 0 ? scope.flag : nil)
                accepted.withLock { $0[index] = result }
            }
        }
        try await NativeTestWait.until("both scoped producers blocked", timeout: .seconds(3), polling: .milliseconds(2),
                                       diagnostics: { "waiting=\(box.waiting)" }, { box.waiting == 2 })
        box.cancel(scope.flag)
        try await NativeTestWait.until("only cancelled producer returns", timeout: .seconds(3), polling: .milliseconds(2),
                                       diagnostics: { "waiting=\(box.waiting)" }, { accepted.withLock { $0[0] == 0 } && box.waiting == 1 })
        let first = box.withBatch(limit: 1) { $0.first }
        #expect(first == 0)
        try await NativeTestWait.until("remaining producer admitted", timeout: .seconds(3), polling: .milliseconds(2),
                                       diagnostics: { "waiting=\(box.waiting)" }, { accepted.withLock { $0[1] == MailboxLimits.capacity } })
    }

    @Test func freeingOneBatchWakesAllProducersForItsAvailableSlots() async throws {
        let box = try #require(SessionMailbox<Int>())
        for value in 0..<MailboxLimits.capacity {
            let accepted = box.push(value, wait: false)
            #expect(accepted)
        }
        let accepted = Mutex<[Int]>([])
        for value in 64..<68 {
            DispatchQueue.global().async {
                if box.push(value, wait: true) { accepted.withLock { $0.append(value) } }
            }
        }
        defer { box.close() }
        try await NativeTestWait.until("four mailbox producers waiting", timeout: .seconds(3), polling: .milliseconds(2),
                                      diagnostics: { "waiting=\(box.waiting)" }, { box.waiting == 4 })
        let batch = box.withBatch(limit: 4) { Array($0) }
        #expect(batch == [0, 1, 2, 3])
        try await NativeTestWait.until("four producers admitted by one batch", timeout: .seconds(3), polling: .milliseconds(2),
                                      diagnostics: { "waiting=\(box.waiting), pending=\(box.pending)" }, { accepted.withLock { $0.count == 4 } })
        #expect(accepted.withLock { $0.sorted() } == Array(64..<68))
        #expect(box.pending == MailboxLimits.capacity)
    }
}

/// Only the queue reads or writes this flag while a producer is running.
private nonisolated final class MailboxCancelScope: @unchecked Sendable {
    let flag = UnsafeMutablePointer<Bool>.allocate(capacity: 1)
    init() { flag.initialize(to: false) }
    deinit { flag.deinitialize(count: 1); flag.deallocate() }
}

private nonisolated final class CommandGrid: SessionGridControls, Sendable {
    func apply(_ command: SessionIOCommand) {}
    func resize(_ size: PaneGeometry, retry: Bool) -> Bool { true }
    func resetSynchronizedOutput() {}
    func reportState() -> SessionReportState { .init() }
    func redraw() {}
    func reload(_ configuration: SessionIOConfiguration) {}
}
