import Darwin
import Synchronization

/// Each producer owns one cancellation token. Wake blocked writers while
/// holding the queue mutex to avoid losing a wake between check and wait.
nonisolated final class MailboxCancellation: Sendable {
    private let cancelled: Atomic<Bool>
    init(cancelled: Bool = false) { self.cancelled = Atomic(cancelled) }
    var isCancelled: Bool { cancelled.load(ordering: .relaxed) }
    func markCancelled() { cancelled.store(true, ordering: .relaxed) }
}

nonisolated enum MailboxLimits {
    static let capacity = 64
    static let batchSize = 32
    static let byteBudget = 256 * 1024
}

/// Multiple producers enqueue values under the mutex. A single consumer
/// moves them to its own buffer before running callbacks or releasing owners.
nonisolated final class SessionMailbox<Message>: @unchecked Sendable {
    private var costs = [UInt](repeating: 0, count: MailboxLimits.capacity)
    private let storage: UnsafeMutablePointer<Message>
    private var delivery: UnsafeMutablePointer<Message> { storage + MailboxLimits.capacity }
    private let condition: SessionCondition
    private var head = 0
    private var count = 0
    private var waiters = 0
    private var closed = false

    init?() {
        let stride = MemoryLayout<Message>.stride
        let slots = MailboxLimits.capacity + MailboxLimits.batchSize
        guard stride > 0, stride <= Int.max / slots,
              let condition = SessionCondition(),
              let bytes = malloc(stride * slots) else { return nil }
        self.condition = condition
        storage = bytes.bindMemory(to: Message.self, capacity: slots)
    }

    func push(_ message: Message, cost: UInt = 0, wait: Bool) -> Bool {
        pushCount(message, cost: cost, timeout: wait ? .max : 0, cancellation: nil) > 0
    }

    func cancel(_ flag: MailboxCancellation) {
        condition.withLock {
            flag.markCancelled()
            condition.broadcast()
        }
    }

    func pushCount(_ message: Message, cost: UInt, timeout: UInt64,
                   cancellation: MailboxCancellation?) -> Int {
        let start = timeout > 0 && timeout < .max ? clock_gettime_nsec_np(CLOCK_UPTIME_RAW) : 0
        return condition.withLock {
            while count == MailboxLimits.capacity && !closed && cancellation?.isCancelled != true {
                guard timeout > 0 else { return 0 }
                waiters += 1
                defer { waiters -= 1 }
                if timeout == .max {
                    condition.wait()
                } else {
                    let elapsed = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) &- start
                    guard elapsed < timeout else { return 0 }
                    if !condition.wait(nanoseconds: timeout - elapsed) { return 0 }
                }
            }
            guard !closed && cancellation?.isCancelled != true else { return 0 }
            let tail = (head + count) % MailboxLimits.capacity
            costs[tail] = cost
            (storage + tail).initialize(to: message)
            count += 1
            return count
        }
    }

    /// Move a bounded FIFO prefix in at most two copies. The first message that
    /// reaches the byte budget is accepted whole; its successors stay queued.
    func withBatch<Result>(limit: Int = MailboxLimits.batchSize, _ consume: (UnsafeBufferPointer<Message>) throws -> Result) rethrows -> Result {
        let moved = take(limit: limit)
        defer { delivery.deinitialize(count: moved) }
        return try consume(.init(start: delivery, count: moved))
    }

    private func take(limit: Int) -> Int {
        condition.withLock {
            let maximum = min(count, limit, MailboxLimits.batchSize)
            var remaining = UInt(MailboxLimits.byteBudget)
            var moved = 0
            while moved < maximum && remaining > 0 {
                remaining -= min(remaining, costs[(head + moved) % MailboxLimits.capacity])
                moved += 1
            }
            guard moved > 0 else { return 0 }
            let first = min(moved, MailboxLimits.capacity - head)
            delivery.moveInitialize(from: storage + head, count: first)
            if first < moved { (delivery + first).moveInitialize(from: storage, count: moved - first) }
            head = (head + moved) % MailboxLimits.capacity
            count -= moved
            if waiters > 0 {
                if waiters > 1 && moved >= waiters {
                    condition.broadcast()
                } else {
                    for _ in 0..<min(waiters, moved) { condition.signal() }
                }
            }
            return moved
        }
    }

    var isClosed: Bool { condition.withLock { closed } }
    var pending: Int { condition.withLock { count } }
    var waiting: Int { condition.withLock { waiters } }

    func close() {
        condition.withLock {
            closed = true
            condition.broadcast()
        }
    }

    deinit {
        let first = min(count, MailboxLimits.capacity - head)
        (storage + head).deinitialize(count: first)
        storage.deinitialize(count: count - first)
        free(storage)
    }
}
