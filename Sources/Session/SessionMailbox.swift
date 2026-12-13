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
    private let mutex: UnsafeMutablePointer<pthread_mutex_t>
    private let space: UnsafeMutablePointer<pthread_cond_t>
    private var head = 0
    private var count = 0
    private var waiters = 0
    private var closed = false

    init?() {
        let stride = MemoryLayout<Message>.stride
        let slots = MailboxLimits.capacity + MailboxLimits.batchSize
        guard stride > 0, stride <= Int.max / slots, let bytes = malloc(stride * slots) else { return nil }
        let mutex = UnsafeMutablePointer<pthread_mutex_t>.allocate(capacity: 1)
        let space = UnsafeMutablePointer<pthread_cond_t>.allocate(capacity: 1)
        guard pthread_mutex_init(mutex, nil) == 0 else {
            space.deallocate(); mutex.deallocate(); free(bytes)
            return nil
        }
        guard pthread_cond_init(space, nil) == 0 else {
            pthread_mutex_destroy(mutex); space.deallocate(); mutex.deallocate(); free(bytes)
            return nil
        }
        self.mutex = mutex
        self.space = space
        storage = bytes.bindMemory(to: Message.self, capacity: slots)
    }

    func push(_ message: Message, cost: UInt = 0, wait: Bool) -> Bool {
        pushCount(message, cost: cost, timeout: wait ? .max : 0, cancellation: nil) > 0
    }

    func cancel(_ flag: MailboxCancellation) {
        pthread_mutex_lock(mutex)
        flag.markCancelled()
        pthread_cond_broadcast(space)
        pthread_mutex_unlock(mutex)
    }

    func pushCount(_ message: Message, cost: UInt, timeout: UInt64,
                   cancellation: MailboxCancellation?) -> Int {
        let start = timeout > 0 && timeout < .max ? clock_gettime_nsec_np(CLOCK_UPTIME_RAW) : 0
        pthread_mutex_lock(mutex)
        defer { pthread_mutex_unlock(mutex) }
        while count == MailboxLimits.capacity && !closed && cancellation?.isCancelled != true {
            guard timeout > 0 else { return 0 }
            waiters += 1
            defer { waiters -= 1 }
            if timeout == .max {
                pthread_cond_wait(space, mutex)
            } else {
                let elapsed = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) &- start
                guard elapsed < timeout else { return 0 }
                let left = timeout - elapsed
                var interval = timespec(tv_sec: Int(left / 1_000_000_000), tv_nsec: Int(left % 1_000_000_000))
                if pthread_cond_timedwait_relative_np(space, mutex, &interval) != 0 { return 0 }
            }
        }
        guard !closed && cancellation?.isCancelled != true else { return 0 }
        let tail = (head + count) % MailboxLimits.capacity
        costs[tail] = cost
        (storage + tail).initialize(to: message)
        count += 1
        return count
    }

    /// Move a bounded FIFO prefix in at most two copies. The first message that
    /// reaches the byte budget is accepted whole; its successors stay queued.
    func withBatch<Result>(limit: Int = MailboxLimits.batchSize, _ consume: (UnsafeBufferPointer<Message>) throws -> Result) rethrows -> Result {
        let moved = take(limit: limit)
        defer { delivery.deinitialize(count: moved) }
        return try consume(.init(start: delivery, count: moved))
    }

    private func take(limit: Int) -> Int {
        pthread_mutex_lock(mutex)
        defer { pthread_mutex_unlock(mutex) }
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
                pthread_cond_broadcast(space)
            } else {
                for _ in 0..<min(waiters, moved) { pthread_cond_signal(space) }
            }
        }
        return moved
    }

    var isClosed: Bool {
        pthread_mutex_lock(mutex)
        defer { pthread_mutex_unlock(mutex) }
        return closed
    }

    var pending: Int {
        pthread_mutex_lock(mutex)
        defer { pthread_mutex_unlock(mutex) }
        return count
    }

    var waiting: Int {
        pthread_mutex_lock(mutex)
        defer { pthread_mutex_unlock(mutex) }
        return waiters
    }

    func close() {
        pthread_mutex_lock(mutex)
        closed = true
        pthread_cond_broadcast(space)
        pthread_mutex_unlock(mutex)
    }

    deinit {
        pthread_cond_destroy(space)
        pthread_mutex_destroy(mutex)
        space.deallocate()
        mutex.deallocate()
        let first = min(count, MailboxLimits.capacity - head)
        (storage + head).deinitialize(count: first)
        storage.deinitialize(count: count - first)
        free(storage)
    }
}
