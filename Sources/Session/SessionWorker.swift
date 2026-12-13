import Darwin
import Dispatch
import Synchronization

/// One serial queue owns the session's start, controls, timers and natural
/// child exit. The app can take a published exit even when its mailbox is full.
nonisolated final class SessionWorker: @unchecked Sendable {
    enum Event: Int32 {
        case start = 0, resize = 2, synchronizedOutput, termios = 5, childExit, stop, passwordOn, passwordOff
        case inputMissing, inputFailed, openPTYFailed, forkFailed, nonblockingFailed, invalidLaunch, ptyReadFailed

    }
    typealias Handler = @convention(c) (UnsafeMutableRawPointer, Int32) -> Void
    typealias Batch = @convention(c) (UnsafeMutableRawPointer, UnsafeRawPointer, Int) -> Void
    private struct Sink: @unchecked Sendable {
        let context: UnsafeMutableRawPointer
        let handler: Handler
        let consume: Batch?
        func send(_ event: Event) { handler(context, event.rawValue) }
    }
    struct Exit: Sendable {
        let code: UInt32
        let milliseconds: UInt64
    }

    // Capturing launch input precedes backend preparation. The queue is allocated
    // once its message layout is known and before the first producer is published.
    private(set) var mailbox: SessionMailbox?
    private let queue = DispatchQueue(label: "mistty.session.control", qos: .userInitiated)
    private let signal: DispatchSourceUserDataAdd
    private enum Phase { case idle, started, stopped }
    private let phase = Mutex<Phase>(.idle)
    struct Notices: Sendable {
        var exit: Exit?
        var passwordInput: Bool?
        var failure: SessionFailure?
    }
    private let notices = Mutex(Notices())
    private let didFail = Atomic(false)
    var failed: Bool { didFail.load(ordering: .acquiring) }
    struct Startup: @unchecked Sendable {
        let pty: SessionPTY
        let size: winsize
        let output: any SessionOutput
        let wakeApplication: @Sendable () -> Void
    }
    private let command: SessionCommand?
    private var startupInput: SessionInput?
    private var sink: Sink?
    private var running = false
    private var commands: SessionIOCommands?
    private struct Timer {
        let source: DispatchSourceTimer
        var deadline: DispatchTime
    }
    private var timers: [Event: Timer] = [:]
    private var wakeApplication: (@Sendable () -> Void)?
    private var child: DispatchSourceProcess?
    private var pid: pid_t?
    private var started: UInt64 = 0
    private(set) var runtime: SessionRuntime?

    init(command: SessionCommand? = nil, input: SessionInput? = nil) {
        self.command = command
        startupInput = input
        signal = DispatchSource.makeUserDataAddSource(queue: queue)
        signal.setEventHandler { [weak self] in self?.deliverMailbox() }
        signal.activate()
    }

    convenience init?(messageSize: Int, input: SessionInput? = nil) {
        self.init(input: input)
        guard prepareMailbox(messageSize: messageSize) else { return nil }
    }

    func prepareMailbox(messageSize: Int) -> Bool {
        phase.withLock { phase in
            guard phase == .idle, mailbox == nil, let mailbox = SessionMailbox(stride: messageSize) else { return false }
            self.mailbox = mailbox
            return true
        }
    }

    func prepareCommands(grid: any SessionGridControls) -> Bool {
        guard prepareMailbox(messageSize: SessionIOCommands.stride) else { return false }
        commands = SessionIOCommands(grid: grid)
        return true
    }

    @discardableResult
    func start(context: UnsafeMutableRawPointer, consume: Batch? = nil, handler: @escaping Handler) -> Bool {
        start(Sink(context: context, handler: handler, consume: consume), startup: nil)
    }

    func start(_ startup: Startup) -> Bool { start(nil, startup: startup) }

    private func start(_ receiver: Sink?, startup: Startup?) -> Bool {
        return phase.withLock { phase in
            guard phase == .idle, mailbox != nil, (startup == nil) == (command == nil) else { return false }
            phase = .started
            queue.async { [self] in
                running = true
                sink = receiver
                wakeApplication = startup?.wakeApplication
                if let startup, let command {
                    do {
                        try command.launch(on: self, startup: startup)
                    } catch let failure as SessionRuntime.StartupError {
                        publishFailure(.init(failure))
                    } catch {
                        publishFailure(.init(SessionRuntime.StartupError.invalid))
                    }
                } else {
                    receiver?.send(.start)
                }
                startupInput = nil
                // Queued messages may predate installation of the handler.
                deliverMailbox()
            }
            return true
        }
    }

    private func deliverMailbox() {
        guard running, let mailbox else { return }
        if let commands {
            commands.drain(mailbox, worker: self)
        } else if let sink, let consume = sink.consume {
            let count = mailbox.take(into: mailbox.delivery, limit: SessionMailbox.batchSize)
            consume(sink.context, mailbox.delivery, count)
        } else { return }
        if mailbox.pending > 0 { notify() }
    }

    func notify() { signal.add(data: 1) }

    /// Called only from an event on this queue. An existing first-deadline
    /// timer is retained for resize and selection. Synchronized output resets it.
    func schedule(_ event: Event, milliseconds: Int, reset: Bool) {
        let deadline = DispatchTime.now() + .milliseconds(milliseconds)
        if var timer = timers[event] {
            if reset {
                timer.deadline = deadline
                timers[event] = timer
                timer.source.schedule(deadline: deadline)
            }
            return
        }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timers[event] = Timer(source: timer, deadline: deadline)
        timer.setEventHandler { [weak self] in
            guard let self, let current = self.timers[event] else { return }
            if DispatchTime.now() < current.deadline {
                current.source.schedule(deadline: current.deadline)
                return
            }
            self.timers.removeValue(forKey: event)
            current.source.cancel()
            if event == .termios {
                self.checkMode()
            } else if self.commands?.timer(event, worker: self) != true {
                self.sink?.send(event)
            }
        }
        timer.schedule(deadline: deadline)
        timer.activate()
    }

    func launch(pty: SessionPTY, request: SessionSpawn, output: any SessionOutput) throws(SessionRuntime.StartupError) {
        guard runtime == nil else { throw .invalid }
        runtime = try SessionRuntime(pty: pty, request: request, output: output, input: startupInput, worker: self)
        schedule(.termios, milliseconds: 200, reset: false)
    }

    func focus(_ value: Bool) {
        runtime?.focus(value)
        if value && timers[.termios] == nil { checkMode() }
    }

    private func checkMode() {
        guard let runtime else { return }
        if let password = runtime.changedPasswordMode() {
            if let wakeApplication {
                notices.withLock { $0.passwordInput = password }
                wakeApplication()
            } else {
                sink?.send(password ? .passwordOn : .passwordOff)
            }
        }
        if runtime.focused { schedule(.termios, milliseconds: 200, reset: false) }
    }

    /// Install the exit source on the control queue, then check for an exit
    /// both here and on registration. A very short-lived child may already
    /// be a zombie before Dispatch registers its process event.
    func watch(_ pid: pid_t) {
        self.pid = pid
        started = DispatchTime.now().uptimeNanoseconds
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        child = source
        source.setRegistrationHandler { [weak self] in self?.checkChild() }
        source.setEventHandler { [weak self] in self?.checkChild() }
        source.activate()
        // Never call back into a partially initialized session inline.
        queue.async { [weak self] in self?.checkChild() }
    }

    private func checkChild() {
        guard let pid else { return }
        var status: Int32 = 0
        var result: pid_t
        repeat { result = waitpid(pid, &status, WNOHANG) } while result < 0 && errno == EINTR
        guard result == pid || (result < 0 && errno == ECHILD) else { return }
        self.pid = nil
        child?.cancel()
        child = nil
        // The previous macOS backend reported zero for signal termination.
        let code = (status & 0x7f == 0) ? UInt32((status >> 8) & 0xff) : 0
        let elapsed = (DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
        runtime?.stopWrites()
        notices.withLock { $0.exit = Exit(code: code, milliseconds: elapsed) }
        if let wakeApplication { wakeApplication() } else { sink?.send(.childExit) }
    }

    var displayCommand: SessionBytes? { command?.display }

    /// All fault sources compete for one sticky notice, independently of queue space.
    func publishFailure(_ failure: SessionFailure) {
        let first = notices.withLock { pending in
            guard !failed else { return false }
            pending.failure = failure
            didFail.store(true, ordering: .releasing)
            return true
        }
        if first {
            mailbox?.close()
            notify()
            queue.async { [weak self] in self?.wakeApplication?() }
        }
    }

    func takeNotices() -> Notices {
        notices.withLock { value in
            defer { value = Notices() }
            return value
        }
    }

    func takeExit() -> Exit? { notices.withLock { value in defer { value.exit = nil }; return value.exit } }

    func stopAndJoin() {
        phase.withLock { $0 = .stopped }
        // Release a producer waiting on a full queue before joining its reader.
        mailbox?.close()
        queue.sync {
            startupInput = nil
            defer {
                if let mailbox { commands?.discard(mailbox) }
                commands = nil
            }
            guard running else { return }
            running = false
            let receiver = sink
            sink = nil
            wakeApplication = nil
            signal.cancel()
            for (_, timer) in timers { timer.source.cancel() }
            timers.removeAll()
            child?.cancel()
            child = nil
            // The normal watch is now disarmed. If the child was still live,
            // the session teardown hands it to the asynchronous close reaper.
            if let pid { SessionProcess.reap(pid) }
            pid = nil
            runtime?.close()
            runtime = nil
            receiver?.send(.stop)
        }
    }

    deinit { signal.cancel() }
}
