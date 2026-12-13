import Darwin
import Dispatch
import Foundation
import Synchronization

/// A pane has one joinable thread. Its event handlers and idle compression
/// steps run serially; the window compositor still draws on its own thread.
nonisolated final class TerminalRenderWorker: @unchecked Sendable {
    enum Event: UInt8 { case start, mailbox, timer, compress, finish }
    typealias Handler = @convention(c) (UnsafeMutableRawPointer, UInt8, UInt8) -> UInt16
    typealias Spawn = (inout pthread_t?, UnsafeMutableRawPointer) -> Int32

    private struct Events: OptionSet, Sendable {
        let rawValue: UInt8
        static let mailbox = Self(rawValue: 1)
        static let timer = Self(rawValue: 2)
        static let stop = Self(rawValue: 4)
    }

    private final class Signal: Sendable {
        let semaphore = DispatchSemaphore(value: 0)
        let pending = Mutex<Events>([])

        func post(_ event: Events) {
            let wake = pending.withLock {
                let empty = $0.isEmpty
                $0.insert(event)
                return empty
            }
            if wake { semaphore.signal() }
        }

        func wait(until deadline: DispatchTime?) -> Events {
            _ = semaphore.wait(timeout: deadline ?? .distantFuture)
            return pending.withLock {
                let events = $0
                $0 = []
                return events
            }
        }
    }

    private enum Phase { case ready, running(pthread_t), stopped }
    private let lifecycle = NSLock()
    private var phase = Phase.ready
    private let signal: Signal
    let scheduler: TerminalFrameScheduler
    private var receiver: (UnsafeMutableRawPointer, Handler)?

    init(slowBlink: Bool = false) {
        let signal = Signal()
        self.signal = signal
        scheduler = TerminalFrameScheduler(blinkInterval: slowBlink ? 3_000 : 600) { signal.post(.timer) }
    }

    func start(context: UnsafeMutableRawPointer, handler: @escaping Handler, spawn: Spawn = spawnThread) -> Int32 {
        lifecycle.withLock {
            guard case .ready = phase else { return EALREADY }
            receiver = (context, handler)
            var thread: pthread_t?
            let result = spawn(&thread, Unmanaged.passUnretained(self).toOpaque())
            guard result == 0 else { receiver = nil; return result }
            phase = .running(thread!)
            return 0
        }
    }

    // Preserve the 16 MiB stack used by the rendering and terminal routines.
    private static func spawnThread(_ thread: inout pthread_t?, _ context: UnsafeMutableRawPointer) -> Int32 {
        var attributes = pthread_attr_t()
        let result = pthread_attr_init(&attributes)
        guard result == 0 else { return result }
        defer { pthread_attr_destroy(&attributes) }
        let stack = pthread_attr_setstacksize(&attributes, 16 * 1024 * 1024)
        guard stack == 0 else { return stack }
        let guardSize = pthread_attr_setguardsize(&attributes, Int(getpagesize()))
        guard guardSize == 0 else { return guardSize }
        return pthread_create(&thread, &attributes, { context in
            let worker = Unmanaged<TerminalRenderWorker>.fromOpaque(context).takeUnretainedValue()
            pthread_setname_np("renderer")
            var saved = stack_t()
            let bytes = 1 << 18
            guard let memory = malloc(bytes) else { preconditionFailure("Unable to allocate the render thread signal stack") }
            var alternate = stack_t(ss_sp: memory, ss_size: bytes, ss_flags: 0)
            guard sigaltstack(&alternate, &saved) == 0 else { preconditionFailure("Unable to install the render thread signal stack") }
            defer {
                // Darwin validates the stack size even when disabling an alternate stack.
                if saved.ss_flags & SS_DISABLE != 0 {
                    saved = alternate
                    saved.ss_flags = SS_DISABLE
                }
                if sigaltstack(&saved, nil) != 0 { preconditionFailure("Unable to restore the render thread signal stack") }
                free(memory)
            }
            autoreleasepool { worker.run() }
            return nil
        }, context)
    }

    func notify() { signal.post(.mailbox) }

    func stopAndJoin() {
        lifecycle.withLock {
            switch phase {
            case .stopped: return
            case .running(let thread):
                signal.post(.stop)
                let result = pthread_join(thread, nil)
                precondition(result == 0)
            case .ready: break
            }
            scheduler.stop()
            receiver = nil
            phase = .stopped
        }
    }

    private func run() {
        let (context, handler) = receiver!
        _ = handler(context, Event.start.rawValue, 0)
        var deadline: DispatchTime?
        while true {
            let events = signal.wait(until: deadline)
            if events.contains(.stop) { break }
            autoreleasepool {
                if events.contains(.mailbox) {
                    let delay = handler(context, Event.mailbox.rawValue, deadline == nil ? 0 : 1)
                    if delay > 0 { deadline = .now() + .milliseconds(Int(delay)) }
                }
                if events.contains(.timer) {
                    let (ready, visible) = scheduler.take()
                    _ = handler(context, Event.timer.rawValue, ready.rawValue | (visible ? 4 : 0))
                }
                // Check after every bounded mailbox batch so a steady stream
                // of redraws cannot starve a due compression step.
                if let due = deadline, due <= .now() {
                    let delay = handler(context, Event.compress.rawValue, 0)
                    deadline = delay == 0 ? nil : .now() + .milliseconds(Int(delay))
                }
            }
        }
        _ = handler(context, Event.finish.rawValue, 0)
    }

    static func setPriority(visible: Bool, focused: Bool) -> Int32 {
        let priority = visible ? (focused ? QOS_CLASS_USER_INTERACTIVE : QOS_CLASS_USER_INITIATED) : QOS_CLASS_UTILITY
        return pthread_set_qos_class_self_np(priority, 0)
    }
}
