import Darwin
import Foundation
import Synchronization

/// One native mutex orders parser, control, input, search and scene access.
/// A hot PTY reader briefly yields after releasing the lock when a snapshot
/// or interactive input is waiting. Demand is advisory, never a data fence.
nonisolated final class SessionGridLock: @unchecked Sendable {
    let search = SessionSearchSignal()
    private let gate = NSLock()
    private let waiters = Atomic<Int>(0)
    private let handoff = SessionCondition()!
    private var generation: UInt64 = 0
    private static let yieldBudgetNanoseconds: UInt64 = 1_000_000

    var requested: Bool { waiters.load(ordering: .relaxed) > 0 }

    func acquire(demand: Bool = false) {
        if demand { waiters.wrappingAdd(1, ordering: .relaxed) }
        gate.lock()
        if demand { waiters.wrappingSubtract(1, ordering: .relaxed) }
    }

    func release(demand: Bool = false) {
        gate.unlock()
        if demand {
            handoff.withLock {
                generation &+= 1
                handoff.broadcast()
            }
        }
    }

    func yieldToDemand() {
        guard requested else { return }
        let startTime = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        handoff.withLock {
            let startGeneration = generation
            while startGeneration == generation && requested {
                let elapsed = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) &- startTime
                guard elapsed < Self.yieldBudgetNanoseconds else { break }
                if !handoff.wait(nanoseconds: Self.yieldBudgetNanoseconds - elapsed) { break }
            }
        }
    }

    func tryRead<T>(_ body: () -> T) -> T? {
        guard gate.try() else { return nil }
        defer { gate.unlock() }
        return body()
    }

    /// Only synchronous queue waits may temporarily release the lock.
    func unlocked<T>(_ body: () -> T) -> T {
        gate.unlock()
        defer { gate.lock() }
        return body()
    }
}

/// Producers may already hold the grid lock. Detaching this independent
/// subscription fences every producer before the search queue is joined.
nonisolated final class SessionSearchSignal: Sendable {
    private struct State: Sendable {
        var worker: TerminalSearchWorker?
        var visible = true
        var dirty = false
    }

    private let listening = Atomic<Bool>(false)
    private let state = Mutex(State())

    func subscribe(_ worker: TerminalSearchWorker?) {
        state.withLock {
            $0.worker = worker
            $0.dirty = false
            listening.store(worker != nil, ordering: .releasing)
        }
    }

    func notify() {
        guard listening.load(ordering: .acquiring) else { return }
        state.withLock {
            guard !$0.dirty else { return }
            $0.dirty = true
            if $0.visible { $0.worker?.notify() }
        }
    }

    func setVisible(_ visible: Bool) {
        state.withLock {
            guard $0.visible != visible else { return }
            $0.visible = visible
            $0.dirty = true
            if visible { $0.worker?.notify() }
        }
    }

    var pending: Bool { state.withLock { $0.dirty && $0.visible } }

    func consume() -> Bool {
        state.withLock {
            guard $0.visible && $0.dirty else { return false }
            $0.dirty = false
            return true
        }
    }
}
