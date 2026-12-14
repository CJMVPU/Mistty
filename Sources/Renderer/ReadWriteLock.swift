import Darwin

/// RAII wrapper around `pthread_rwlock_t` for shared font/atlas caches.
nonisolated final class ReadWriteLock: @unchecked Sendable {
    private let storage: UnsafeMutablePointer<pthread_rwlock_t>

    init?(allocate: (Int, Int) -> UnsafeMutableRawPointer? = { calloc($0, $1) }) {
        guard let raw = allocate(1, MemoryLayout<pthread_rwlock_t>.stride) else { return nil }
        let pointer = raw.bindMemory(to: pthread_rwlock_t.self, capacity: 1)
        pointer.initialize(to: pthread_rwlock_t())
        guard pthread_rwlock_init(pointer, nil) == 0 else {
            pointer.deinitialize(count: 1)
            free(pointer)
            return nil
        }
        storage = pointer
    }

    deinit {
        let status = pthread_rwlock_destroy(storage)
        precondition(status == 0)
        storage.deinitialize(count: 1)
        free(storage)
    }

    func lockRead() {
        precondition(pthread_rwlock_rdlock(storage) == 0)
    }

    func lockWrite() {
        precondition(pthread_rwlock_wrlock(storage) == 0)
    }

    func unlock() {
        precondition(pthread_rwlock_unlock(storage) == 0)
    }

    func withReadLock<Result>(_ body: () throws -> Result) rethrows -> Result {
        lockRead()
        defer { unlock() }
        return try body()
    }

    func withWriteLock<Result>(_ body: () throws -> Result) rethrows -> Result {
        lockWrite()
        defer { unlock() }
        return try body()
    }
}
