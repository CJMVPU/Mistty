import Darwin

/// The native worker and its producers exchange opaque, move-only messages.
/// The consumer handles or disposes each accepted payload exactly once.
nonisolated final class SessionMailbox: @unchecked Sendable {
    static let capacity = 64
    static let batchSize = 32
    static let byteBudget = 256 * 1024
    private var costs = [UInt](repeating: 0, count: capacity)
    // Each queue has a single consumer that borrows this batch until synchronous delivery returns.
    var delivery: UnsafeMutableRawPointer { storage.advanced(by: Self.capacity * stride) }
    let stride: Int
    private let storage: UnsafeMutableRawPointer
    private let mutex: UnsafeMutablePointer<pthread_mutex_t>
    private let space: UnsafeMutablePointer<pthread_cond_t>
    private var head = 0
    private var count = 0
    private var waiters = 0
    private var closed = false

    init?(stride: Int) {
        let slots = Self.capacity + Self.batchSize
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
        self.stride = stride
        storage = bytes
    }

    func push(_ message: UnsafeRawPointer, cost: UInt = 0, wait: Bool) -> Bool {
        pushCount(message, cost: cost, timeout: wait ? .max : 0, cancellation: nil) > 0
    }

    func cancel(_ flag: UnsafeMutablePointer<Bool>) {
        pthread_mutex_lock(mutex)
        flag.pointee = true
        pthread_cond_broadcast(space)
        pthread_mutex_unlock(mutex)
    }

    func pushCount(_ message: UnsafeRawPointer, cost: UInt, timeout: UInt64,
                   cancellation: UnsafePointer<Bool>?) -> Int {
        let start = timeout > 0 && timeout < .max ? clock_gettime_nsec_np(CLOCK_UPTIME_RAW) : 0
        pthread_mutex_lock(mutex)
        defer { pthread_mutex_unlock(mutex) }
        while count == Self.capacity && !closed && cancellation?.pointee != true {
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
        guard !closed && cancellation?.pointee != true else { return 0 }
        let tail = (head + count) % Self.capacity
        costs[tail] = cost
        memcpy(storage.advanced(by: tail * stride), message, stride)
        count += 1
        return count
    }

    /// Move a bounded FIFO prefix in at most two copies. The first message that
    /// reaches the byte budget is accepted whole; its successors stay queued.
    func take(into target: UnsafeMutableRawPointer, limit: Int) -> Int {
        pthread_mutex_lock(mutex)
        defer { pthread_mutex_unlock(mutex) }
        let maximum = min(count, limit, Self.batchSize)
        var remaining = UInt(Self.byteBudget)
        var moved = 0
        while moved < maximum && remaining > 0 {
            remaining -= min(remaining, costs[(head + moved) % Self.capacity])
            moved += 1
        }
        guard moved > 0 else { return 0 }
        let first = min(moved, Self.capacity - head)
        memcpy(target, storage.advanced(by: head * stride), first * stride)
        if first < moved { memcpy(target.advanced(by: first * stride), storage, (moved - first) * stride) }
        head = (head + moved) % Self.capacity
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
        free(storage)
    }
}
