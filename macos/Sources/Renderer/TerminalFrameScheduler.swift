import Dispatch
import Synchronization

/// One-shot content timers for a pane. Window display callbacks own smooth motion.
nonisolated final class TerminalFrameScheduler: Sendable {
    struct Events: OptionSet, Sendable {
        let rawValue: UInt8
        static let image = Self(rawValue: 1)
        static let blink = Self(rawValue: 2)
    }

    struct Deadlines {
        var image, blink: UInt64?
        var ready: Events = []
        var cursorVisible = true
        var stopped = false

        var next: UInt64? {
            if let image, let blink { return min(image, blink) }
            return image ?? blink
        }

        /// Times are in uptime nanoseconds. Kitty supplies its remaining playback time in milliseconds.
        mutating func update(now: UInt64, imageDelay: UInt64?, blinkInterval: UInt64?, resetBlink: Bool) {
            guard !stopped else { return }
            if let imageDelay {
                if !ready.contains(.image) {
                    let deadline = Self.after(now, milliseconds: max(8, imageDelay))
                    image = min(image ?? deadline, deadline)
                }
            } else {
                image = nil
                ready.remove(.image)
            }
            if resetBlink || blinkInterval == nil {
                cursorVisible = true
                blink = nil
                ready.remove(.blink)
            }
            if let blinkInterval, blink == nil, !ready.contains(.blink) {
                blink = Self.after(now, milliseconds: blinkInterval)
            }
        }

        mutating func expire(at now: UInt64) -> Bool {
            let wasEmpty = ready.isEmpty
            if let image, image <= now {
                self.image = nil
                ready.insert(.image)
            }
            if let blink, blink <= now {
                self.blink = nil
                ready.insert(.blink)
            }
            return wasEmpty && !ready.isEmpty
        }

        mutating func take(now: UInt64, blinkInterval: UInt64) -> Events {
            let events = ready
            ready = []
            if events.contains(.blink) {
                cursorVisible.toggle()
                blink = Self.after(now, milliseconds: blinkInterval)
            }
            return events
        }

        private static func after(_ now: UInt64, milliseconds: UInt64) -> UInt64 {
            let (delta, tooLong) = milliseconds.multipliedReportingOverflow(by: 1_000_000)
            let (deadline, overflow) = now.addingReportingOverflow(delta)
            return tooLong || overflow ? .max : deadline
        }
    }

    private let state = Mutex(Deadlines())
    private let source: any DispatchSourceTimer
    private let blinkInterval: UInt64
    private let wake: @Sendable () -> Void

    init(blinkInterval: UInt64 = 600, wake: @escaping @Sendable () -> Void) {
        self.blinkInterval = blinkInterval
        self.wake = wake
        source = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        source.setEventHandler { [weak self] in self?.fired() }
        source.activate()
    }

    func update(imageDelay: UInt64?, blinking: Bool, resetBlink: Bool = false) -> Bool {
        state.withLock { value in
            let previous = value.next
            value.update(now: DispatchTime.now().uptimeNanoseconds, imageDelay: imageDelay,
                         blinkInterval: blinking ? blinkInterval : nil, resetBlink: resetBlink)
            if previous != value.next { arm(value.next) }
            return value.cursorVisible
        }
    }

    func take() -> (Events, Bool) {
        state.withLock { value in
            let previous = value.next
            let events = value.take(now: DispatchTime.now().uptimeNanoseconds, blinkInterval: blinkInterval)
            if previous != value.next { arm(value.next) }
            return (events, value.cursorVisible)
        }
    }

    /// The callback only posts a worker signal. Holding the same lock until it returns
    /// guarantees the worker can release its signal handle as soon as stop returns.
    func stop() {
        state.withLock { value in
            guard !value.stopped else { return }
            value = Deadlines(stopped: true)
            source.cancel()
        }
    }

    private func fired() {
        state.withLock { value in
            guard !value.stopped else { return }
            let notify = value.expire(at: DispatchTime.now().uptimeNanoseconds)
            // A superseded source event can arrive early. Re-arm the surviving deadline.
            arm(value.next)
            if notify { wake() }
        }
    }

    private func arm(_ deadline: UInt64?) {
        source.schedule(deadline: deadline.map { DispatchTime(uptimeNanoseconds: $0) } ?? .distantFuture)
    }
}
