import Dispatch

nonisolated enum TerminalSearchWorkerEvent: UInt8 { case mailbox, step, refresh, quit }

/// Searches make progress in bounded steps on a serial utility queue. Input
/// and navigation can wake it immediately; output bursts share a refresh timer.
nonisolated final class TerminalSearchWorker: @unchecked Sendable {

    private let queue = DispatchQueue(label: "mistty.search", qos: .utility)
    private let signal: DispatchSourceUserDataOr
    private let timer: DispatchSourceTimer
    private var sink: (@Sendable (TerminalSearchWorkerEvent) -> Bool)?
    private var stopped = false
    private var refreshPending = false

    init() {
        signal = DispatchSource.makeUserDataOrSource(queue: queue)
        timer = DispatchSource.makeTimerSource(queue: queue)
        signal.setEventHandler { [weak self] in self?.performWork() }
        timer.setEventHandler { [weak self] in
            guard let self, refreshPending, let sink else { return }
            refreshPending = false
            _ = sink(.refresh)
            scheduleStep()
        }
    }

    // Notifications published before startup accumulate on the suspended source.

    func start(_ receiver: @escaping @Sendable (TerminalSearchWorkerEvent) -> Bool) {
        queue.sync {
            precondition(!stopped && sink == nil)
            sink = receiver
            signal.activate()
            timer.activate()
        }
    }

    func notify() { signal.or(data: 1) }
    private func scheduleStep() { signal.or(data: 2) }

    private func performWork() {
        guard let sink else { return }
        if signal.data & 1 != 0, sink(.mailbox), !refreshPending {
            refreshPending = true
            timer.schedule(deadline: .now() + .milliseconds(24))
        }
        // A search may find thousands of matches in a single history page.
        // Avoid scheduling a separate dispatch event for each one. Yield after
        // one millisecond or sixteen steps so a new query can supersede it.
        let start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<16 {
            guard sink(.step) else { return }
            if DispatchTime.now().uptimeNanoseconds - start >= 1_000_000 { break }
        }
        scheduleStep()
    }

    // The owner detaches producers before calling stop. Clearing the sink on
    // the queue fences every callback before its borrowed context is released.
    func stop() {
        queue.sync {
            guard !stopped else { return }
            stopped = true
            signal.cancel()
            timer.cancel()
            if let receiver = sink {
                sink = nil
                _ = receiver(.quit)
            } else {
                signal.activate()
                timer.activate()
            }
        }
    }
}
