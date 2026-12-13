import Darwin
import Dispatch

/// The gather queue owns the ring indices and the read source. A published slot
/// belongs to the serial parser until its acknowledgement returns to gather.
nonisolated final class SessionReader: @unchecked Sendable {
    typealias Consume = @Sendable (UnsafeRawBufferPointer) -> Void
    typealias Failure = @Sendable (Int32) -> Void

    private static let capacity = 64 * 1024
    private static let slotCount = 4
    private let storage = UnsafeMutableRawPointer.allocate(byteCount: capacity * slotCount, alignment: 64)
    private let gather = DispatchQueue(label: "mistty.session.gather", qos: .userInitiated)
    private let parser = DispatchQueue(label: "mistty.session.parse", qos: .userInitiated)
    private let unregistered = DispatchGroup()
    private let source: DispatchSourceRead
    private let timer: DispatchSourceTimer
    private let fd: Int32
    private let consume: Consume
    private let fail: Failure

    private var head = 0
    private var pending = 0
    private var filled = 0
    private var bridgeStart: UInt64?
    private var flushDeadline: UInt64?
    private var suspended = false
    private var finished = false

    /// The owner keeps the PTY descriptor live until stopAndJoin returns.
    static func start(fd: Int32, consume: @escaping Consume, fail: @escaping Failure) -> SessionReader? {
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { return nil }
        return SessionReader(fd: fd, consume: consume, fail: fail)
    }

    private init(fd: Int32, consume: @escaping Consume, fail: @escaping Failure) {
        self.fd = fd
        self.consume = consume
        self.fail = fail
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: gather)
        timer = DispatchSource.makeTimerSource(queue: gather)
        unregistered.enter()
        source.setCancelHandler { [unregistered] in unregistered.leave() }
        source.setEventHandler { [weak self] in self?.readAvailable() }
        timer.setEventHandler { [weak self] in
            guard let self, !self.finished, let deadline = self.flushDeadline,
                  DispatchTime.now().uptimeNanoseconds >= deadline else { return }
            self.publish()
        }
        timer.schedule(deadline: .distantFuture)
        timer.activate()
        source.activate()
    }

    func stopAndJoin() {
        gather.sync { finish() }
        unregistered.wait()
        parser.sync {}
        gather.sync {}
    }

    deinit { storage.deallocate() }

    private func readAvailable() {
        guard !finished, !suspended else { return }
        var spins = 0
        while pending < Self.slotCount {
            let destination = storage.advanced(by: head * Self.capacity + filled)
            let count = read(fd, destination, Self.capacity - filled)
            if count > 0 {
                filled += count
                spins = 0
                if filled == Self.capacity { publish() }
                continue
            }
            if count == 0 { return finish() }
            let code = errno
            switch code {
            case EINTR:
                continue
            case EIO, EBADF:
                // Darwin PTYs can report EIO when their last child endpoint closes.
                return finish()
            case EAGAIN:
                // Small writes are interactive. On a saturated PTY, bridge the
                // short kernel refill gap while an older batch is still parsing.
                if filled >= 1024 && spins < 16 {
                    spins += 1
                    continue
                }
                if filled >= 1024 && pending > 0 {
                    let now = DispatchTime.now().uptimeNanoseconds
                    let start = bridgeStart ?? now
                    bridgeStart = start
                    let deadline = min(now + 1_000_000, start + 3_000_000)
                    if now < deadline {
                        flushDeadline = deadline
                        timer.schedule(deadline: DispatchTime(uptimeNanoseconds: deadline))
                        return
                    }
                }
                publish()
                return
            default:
                return finish(failure: code)
            }
        }
    }

    private func publish() {
        guard filled > 0 else { return }
        if flushDeadline != nil { timer.schedule(deadline: .distantFuture) }
        bridgeStart = nil
        flushDeadline = nil
        let slot = head
        let count = filled
        head = (head + 1) % Self.slotCount
        pending += 1
        filled = 0
        if pending == Self.slotCount && !finished {
            suspended = true
            source.suspend()
        }
        parser.async { [self] in
            let bytes = UnsafeRawBufferPointer(start: storage.advanced(by: slot * Self.capacity), count: count)
            consume(bytes)
            gather.async { [self] in
                pending -= 1
                guard !finished else { return }
                if suspended {
                    suspended = false
                    source.resume()
                }
                // Once the parser is idle even a one-millisecond refill wait
                // would be visible. Hand it any partial batch immediately.
                if pending == 0 { publish() }
            }
        }
    }

    private func finish(failure: Int32? = nil) {
        guard !finished else { return }
        finished = true
        publish()
        if suspended { source.resume() }
        timer.cancel()
        source.cancel()
        if let failure { parser.async { [fail] in fail(failure) } }
    }
}
