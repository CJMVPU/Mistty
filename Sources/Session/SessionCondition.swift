import Darwin

/// RAII mutex + condition variable with monotonic relative timed waits.
nonisolated final class SessionCondition: @unchecked Sendable {
    private let mutex: UnsafeMutablePointer<pthread_mutex_t>
    private let cond: UnsafeMutablePointer<pthread_cond_t>

    init?() {
        let mutex = UnsafeMutablePointer<pthread_mutex_t>.allocate(capacity: 1)
        let cond = UnsafeMutablePointer<pthread_cond_t>.allocate(capacity: 1)
        guard pthread_mutex_init(mutex, nil) == 0 else {
            cond.deallocate()
            mutex.deallocate()
            return nil
        }
        guard pthread_cond_init(cond, nil) == 0 else {
            pthread_mutex_destroy(mutex)
            cond.deallocate()
            mutex.deallocate()
            return nil
        }
        self.mutex = mutex
        self.cond = cond
    }

    deinit {
        pthread_cond_destroy(cond)
        pthread_mutex_destroy(mutex)
        cond.deallocate()
        mutex.deallocate()
    }

    func withLock<Result>(_ body: () throws -> Result) rethrows -> Result {
        pthread_mutex_lock(mutex)
        defer { pthread_mutex_unlock(mutex) }
        return try body()
    }

    /// Must be called while holding the lock via `withLock`.
    func wait() {
        pthread_cond_wait(cond, mutex)
    }

    /// Must be called while holding the lock via `withLock`.
    /// Returns `true` if signalled before `nanoseconds` elapsed, `false` on timeout or error.
    @discardableResult
    func wait(nanoseconds: UInt64) -> Bool {
        var interval = timespec(
            tv_sec: Int(nanoseconds / 1_000_000_000),
            tv_nsec: Int(nanoseconds % 1_000_000_000)
        )
        return pthread_cond_timedwait_relative_np(cond, mutex, &interval) == 0
    }

    /// Must be called while holding the lock via `withLock`.
    func signal() {
        pthread_cond_signal(cond)
    }

    /// Must be called while holding the lock via `withLock`.
    func broadcast() {
        pthread_cond_broadcast(cond)
    }
}
