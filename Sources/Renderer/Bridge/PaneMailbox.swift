import Foundation
import Synchronization

/// Each queued update and each active scene retains its own resources.
nonisolated enum PaneCommand {
    case focus(Bool)
    case visible(Bool)
    case blink
    case resize(PaneGeometry)
    case font(RenderFontGrid)
    case style(PaneStyleUpdate)
    case crash
}

/// Bounded single-consumer ring. The driver runs without the condition lock,
/// including when releasing a discarded style or font grid.
nonisolated final class PaneMailbox: @unchecked Sendable {
    private let condition = NSCondition()
    private var ring = [PaneCommand?](repeating: nil, count: MailboxLimits.capacity)
    private var head = 0
    private var count = 0
    private var waiters = 0
    private var closed = false

    var pending: Int { condition.withLock { count } }
    var waiting: Int { condition.withLock { waiters } }

    func push(_ command: PaneCommand, wait: Bool = true) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        while count == ring.count && !closed {
            guard wait else { return false }
            waiters += 1
            condition.wait()
            waiters -= 1
        }
        guard !closed else { return false }
        ring[(head + count) % ring.count] = command
        count += 1
        return true
    }

    private func pop() -> PaneCommand? {
        condition.lock()
        defer { condition.unlock() }
        guard count != 0 else { return nil }
        let command = ring[head]
        ring[head] = nil
        head = (head + 1) % ring.count
        count -= 1
        if waiters > 0 { condition.signal() }
        return command
    }

    /// Later arrivals and the suffix after a failed adoption get another wake.
    func drain(_ apply: (PaneCommand) -> Bool) -> Bool {
        let budget = min(MailboxLimits.batchSize, pending)
        for _ in 0..<budget {
            guard let command = pop() else { break }
            if !apply(command) { break }
        }
        return pending != 0
    }

    func close() {
        condition.withLock {
            closed = true
            condition.broadcast()
        }
    }

    /// Only after joining the consumer. Before that point it can still be
    /// using the grid referenced by the oldest transfer.
    func discard() {
        close()
        while pop() != nil {}
    }

    deinit { discard() }
}
