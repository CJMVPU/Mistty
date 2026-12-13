import Darwin
import Dispatch
import GhosttyKit
import Synchronization
import Testing
@testable import Ghostty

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
        for _ in 0..<(SessionMailbox.capacity / 2) {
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
        var colors = [ghostty_config_color_s](repeating: .init(r: 1, g: 2, b: 3), count: 256)
        var enquiry = Array("before".utf8)
        let settings = colors.withUnsafeBufferPointer { palette in
            enquiry.withUnsafeBufferPointer { bytes in
                var defaults = ghostty_session_defaults_s()
                defaults.grid.palette = palette.baseAddress
                defaults.enquiry = .init(bytes: bytes.baseAddress, count: bytes.count)
                defaults.clipboard_write_limit = -1
                return SessionIOConfiguration(defaults, dark: true)
            }
        }
        colors[8].r = 42
        enquiry[0] = 0
        #expect(settings.grid.palette?[8] == 0x030201)
        #expect(settings.enquiry == Array("before".utf8))
        #expect(settings.clipboardLimit == Int.max)
    }

    @Test func wrappedBatchKeepsFIFOAndLeavesMessagesAfterTheByteBudget() throws {
        let box = try #require(SessionMailbox(stride: MemoryLayout<Int>.stride))
        func push(_ value: Int, cost: UInt = 0) -> Bool {
            withUnsafePointer(to: value) { box.push($0, cost: cost, wait: false) }
        }
        func take(_ limit: Int) -> [Int] {
            withUnsafeTemporaryAllocation(of: Int.self, capacity: limit) { buffer in
                let used = box.take(into: buffer.baseAddress!, limit: limit)
                return Array(buffer.prefix(used))
            }
        }
        for value in 0..<60 { #expect(push(value)) }
        #expect(take(64) == Array(0..<32))
        #expect(take(20) == Array(32..<52))
        for value in 60..<93 { #expect(push(value, cost: value == 70 ? .max : 0)) }
        #expect(take(64) == Array(52...70))
        #expect(take(64) == Array(71..<93))
        #expect(take(1).isEmpty)
        #expect(push(1, cost: UInt(SessionMailbox.byteBudget - 1)))
        #expect(push(2, cost: 1))
        #expect(push(3))
        #expect(take(32) == [1, 2])
        #expect(take(32) == [3])
    }

    @Test func cancellingOneBlockedProducerPreservesTheOtherWaiter() async throws {
        let box = try #require(SessionMailbox(stride: MemoryLayout<Int>.stride))
        defer { box.close() }
        for value in 0..<SessionMailbox.capacity {
            #expect(withUnsafePointer(to: value) { box.push($0, wait: false) })
        }
        let scope = MailboxCancelScope()
        let accepted = Mutex<[Int: Int]>([:])
        for index in 0..<2 {
            DispatchQueue.global().async {
                let result = withUnsafePointer(to: index) {
                    box.pushCount($0, cost: 0, timeout: .max, cancellation: index == 0 ? scope.flag : nil)
                }
                accepted.withLock { $0[index] = result }
            }
        }
        try await NativeTestWait.until("both scoped producers blocked", timeout: .seconds(3), polling: .milliseconds(2),
                                       diagnostics: { "waiting=\(box.waiting)" }, { box.waiting == 2 })
        box.cancel(scope.flag)
        try await NativeTestWait.until("only cancelled producer returns", timeout: .seconds(3), polling: .milliseconds(2),
                                       diagnostics: { "waiting=\(box.waiting)" }, { accepted.withLock { $0[0] == 0 } && box.waiting == 1 })
        var first = -1
        #expect(box.take(into: &first, limit: 1) == 1)
        #expect(first == 0)
        try await NativeTestWait.until("remaining producer admitted", timeout: .seconds(3), polling: .milliseconds(2),
                                       diagnostics: { "waiting=\(box.waiting)" }, { accepted.withLock { $0[1] == SessionMailbox.capacity } })
    }

    @Test func freeingOneBatchWakesAllProducersForItsAvailableSlots() async throws {
        let box = try #require(SessionMailbox(stride: MemoryLayout<Int>.stride))
        for value in 0..<SessionMailbox.capacity {
            let accepted = withUnsafePointer(to: value) { box.push($0, wait: false) }
            #expect(accepted)
        }
        let accepted = Mutex<[Int]>([])
        for value in 64..<68 {
            DispatchQueue.global().async {
                if withUnsafePointer(to: value, { box.push($0, wait: true) }) { accepted.withLock { $0.append(value) } }
            }
        }
        defer { box.close() }
        try await NativeTestWait.until("four mailbox producers waiting", timeout: .seconds(3), polling: .milliseconds(2),
                                      diagnostics: { "waiting=\(box.waiting)" }, { box.waiting == 4 })
        var batch = [Int](repeating: -1, count: 4)
        let count = batch.withUnsafeMutableBytes { box.take(into: $0.baseAddress!, limit: 4) }
        #expect(count == 4 && batch == [0, 1, 2, 3])
        try await NativeTestWait.until("four producers admitted by one batch", timeout: .seconds(3), polling: .milliseconds(2),
                                      diagnostics: { "waiting=\(box.waiting), pending=\(box.pending)" }, { accepted.withLock { $0.count == 4 } })
        #expect(accepted.withLock { $0.sorted() } == Array(64..<68))
        #expect(box.pending == SessionMailbox.capacity)
    }
}

/// Only the queue reads or writes this flag while a producer is running.
private nonisolated final class MailboxCancelScope: @unchecked Sendable {
    let flag = UnsafeMutablePointer<Bool>.allocate(capacity: 1)
    init() { flag.initialize(to: false) }
    deinit { flag.deinitialize(count: 1); flag.deallocate() }
}

private nonisolated final class CommandGrid: SessionGridControls, Sendable {
    func apply(_ command: UnsafePointer<ghostty_io_command_s>) {}
    func resize(_ size: ghostty_pane_geometry_s, retry: Bool) -> Bool { true }
    func resetSynchronizedOutput() {}
    func reportState() -> SessionReportState { .init() }
    func redraw() {}
    func reload(_ configuration: SessionIOConfiguration) {}
}
