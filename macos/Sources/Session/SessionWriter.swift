import Darwin
import Dispatch

/// Requests own, copy or borrow bytes until completion or cancellation.
nonisolated final class SessionWriter: @unchecked Sendable {
    typealias Completion = @convention(c) (UnsafeMutableRawPointer, Int32) -> Void

    private typealias Inline = InlineArray<64, UInt8>
    static let inlineCapacity = MemoryLayout<Inline>.size

    private final class Request: @unchecked Sendable {
        private var borrowed: UnsafeRawBufferPointer
        private var allocation: UnsafeMutableRawPointer?
        private var inline = Inline(repeating: 0)
        private let inlineCount: Int
        let token: UnsafeMutableRawPointer?
        let complete: Completion?
        let finished: (@Sendable () -> Void)?
        let input: Bool
        var offset = 0
        var next: Request?
        var count: Int { inlineCount > 0 ? inlineCount : borrowed.count }

        init(_ bytes: UnsafeRawBufferPointer, _ token: UnsafeMutableRawPointer? = nil, _ complete: Completion? = nil,
             input: Bool = false, finished: (@Sendable () -> Void)? = nil) {
            borrowed = bytes
            self.token = token
            self.complete = complete
            self.finished = finished
            self.input = input
            inlineCount = 0
        }

        convenience init(adopting bytes: UnsafeRawBufferPointer) {
            self.init(bytes)
            allocation = UnsafeMutableRawPointer(mutating: bytes.baseAddress)
        }

        init?(copying bytes: UnsafeRawBufferPointer, linefeed: Bool) {
            var carriageReturns = 0
            if linefeed { for byte in bytes where byte == 13 { carriageReturns += 1 } }
            let (length, overflow) = bytes.count.addingReportingOverflow(carriageReturns)
            guard !overflow, length > 0 else { return nil }
            token = nil
            complete = nil
            finished = nil
            input = false
            inlineCount = length <= SessionWriter.inlineCapacity ? length : 0
            borrowed = .init(start: nil, count: 0)
            func fill(_ target: UnsafeMutableRawPointer) {
                if carriageReturns == 0 {
                    memcpy(target, bytes.baseAddress!, bytes.count)
                } else {
                    var output = target.assumingMemoryBound(to: UInt8.self)
                    for byte in bytes {
                        output.pointee = byte
                        output += 1
                        if byte == 13 { output.pointee = 10; output += 1 }
                    }
                }
            }
            if inlineCount > 0 {
                withUnsafeMutableBytes(of: &inline) { fill($0.baseAddress!) }
            } else {
                guard let storage = malloc(length) else { return nil }
                allocation = storage
                borrowed = .init(start: storage, count: length)
                fill(storage)
            }
        }

        func write(to descriptor: Int32, count: Int) -> Int {
            if inlineCount > 0 {
                return withUnsafeBytes(of: &inline) { Darwin.write(descriptor, $0.baseAddress!.advanced(by: offset), count) }
            }
            return Darwin.write(descriptor, borrowed.baseAddress!.advanced(by: offset), count)
        }

        func finish(_ code: Int32) {
            if let token { complete?(token, code) }
            finished?()
        }

        #if CGHOSTTY_TEST_NATIVE
        var heapBytes: Int { allocation.map { malloc_size($0) } ?? 0 }
        #endif

        deinit { free(allocation) }
    }

    private struct FIFO {
        var head: Request?
        var tail: Request?

        mutating func append(_ first: Request, through last: Request) {
            if let tail { tail.next = first } else { head = first }
            tail = last
        }

        mutating func popFirst() -> Request? {
            guard let first = head else { return nil }
            head = first.next
            first.next = nil
            if head == nil { tail = nil }
            return first
        }
    }

    private struct Failure: @unchecked Sendable {
        let context: UnsafeMutableRawPointer
        let report: Completion
    }

    private var input: SessionInput?
    private var inputWatcher: DispatchSourceRead?
    private var inputFault: Failure?
    private var inputFailed = false
    private let queue = DispatchQueue(label: "mistty.session.write", qos: .userInitiated)
    private let cancelled = DispatchGroup()
    private let descriptor: Int32
    private var source: DispatchSourceWrite?
    private var waiting = false
    private var stopped = false
    private var active = FIFO()
    private var deferred = FIFO()

    init?(descriptor: Int32) {
        let flags = fcntl(descriptor, F_GETFL)
        guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0 else { return nil }
        self.descriptor = descriptor
    }

    func submit(_ bytes: UnsafeRawBufferPointer, token: UnsafeMutableRawPointer, complete: @escaping Completion) {
        enqueue(Request(bytes, token, complete))
    }

    @discardableResult
    func submitCopy(_ bytes: UnsafeRawBufferPointer, linefeed: Bool) -> Bool {
        guard !bytes.isEmpty else { return true }
        guard let item = Request(copying: bytes, linefeed: linefeed) else { return false }
        enqueue(item)
        return true
    }

    #if CGHOSTTY_TEST_NATIVE
    func queuedStorage() -> (requests: Int, bytes: Int) {
        queue.sync {
            var requests = 0
            var bytes = 0
            for fifo in [active, deferred] {
                var next = fifo.head
                while let item = next {
                    requests += 1
                    bytes += item.heapBytes
                    next = item.next
                }
            }
            return (requests, bytes)
        }
    }
    #endif

    func submitBorrowed(_ bytes: UnsafeRawBufferPointer, finished: (@Sendable () -> Void)? = nil) {
        enqueue(Request(bytes, finished: finished))
    }

    /// Transfer a malloc allocation directly to the writer, including if stopped.
    func submitOwned(_ bytes: UnsafeRawBufferPointer) {
        enqueue(Request(adopting: bytes))
    }

    private func enqueue(_ item: Request) {
        queue.async { [self] in
            guard !stopped else {
                item.finish(ECANCELED)
                return
            }
            if input != nil {
                deferred.append(item, through: item)
            } else {
                let idle = active.head == nil
                active.append(item, through: item)
                if idle { drain() }
            }
        }
    }

    func install(_ input: SessionInput, context: UnsafeMutableRawPointer, failed: @escaping Completion) {
        let fault = Failure(context: context, report: failed)
        queue.sync {
            self.input = input
            inputFault = fault
            drain()
        }
    }

    private func advanceInput() -> Bool {
        guard let input, !inputFailed, inputWatcher == nil else { return false }
        switch input.next() {
        case .bytes(let bytes):
            let item = Request(bytes, input: true)
            active.append(item, through: item)
            return true
        case .end:
            self.input = nil
            inputFault = nil
            active = deferred
            deferred = FIFO()
            return active.head != nil
        case .failure(let code):
            failInput(code)
        case .wait(let fd):
            let watcher = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            cancelled.enter()
            // Keep every source descriptor open until Dispatch unregisters.
            watcher.setCancelHandler { [cancelled, input] in withExtendedLifetime(input) { cancelled.leave() } }
            watcher.setEventHandler { [weak self] in
                guard let self, !self.stopped else { return }
                self.inputWatcher?.cancel()
                self.inputWatcher = nil
                self.drain()
            }
            inputWatcher = watcher
            watcher.activate()
        }
        return false
    }

    private func failInput(_ error: Int32) {
        inputFailed = true
        if let fault = inputFault { fault.report(fault.context, error) }
    }

    private func finishFirst(error: Int32) {
        guard let item = active.popFirst() else { return }
        item.finish(error)
        if item.input && error != 0 { failInput(error) }
    }

    func stopAndJoin() {
        queue.sync {
            guard !stopped else { return }
            stopped = true
            if let source {
                if !waiting { source.resume() }
                source.cancel()
            }
            inputWatcher?.cancel()
            inputWatcher = nil
            for pending in [active, deferred] {
                var requests = pending
                while let item = requests.popFirst() {
                    item.finish(ECANCELED)
                }
            }
            active = FIFO()
            deferred = FIFO()
            input = nil
            inputFault = nil
        }
        cancelled.wait()
    }

    private func drain() {
        guard !stopped, !waiting else { return }
        // Yield between bursts so a large paste cannot delay a close request.
        var budget = 256 * 1024
        var attempts = 0
        while budget > 0, attempts < 32 {
            if active.head == nil && !advanceInput() { return }
            guard let item = active.head else { return }
            attempts += 1
            guard item.offset < item.count else {
                finishFirst(error: 0)
                continue
            }
            let count = min(item.count - item.offset, budget)
            let written = item.write(to: descriptor, count: count)
            if written > 0 {
                item.offset += written
                budget -= written
                if item.offset == item.count { finishFirst(error: 0) }
                continue
            }
            let code = written == 0 ? EIO : errno
            if code == EINTR { continue }
            if code == EAGAIN { return waitForSpace() }
            finishFirst(error: code)
        }
        queue.async { [self] in drain() }
    }

    private func waitForSpace() {
        waiting = true
        if let source {
            source.resume()
            return
        }
        let watcher = DispatchSource.makeWriteSource(fileDescriptor: descriptor, queue: queue)
        cancelled.enter()
        watcher.setCancelHandler { [cancelled] in cancelled.leave() }
        watcher.setEventHandler { [weak self] in
            guard let self, self.waiting, !self.stopped else { return }
            self.waiting = false
            self.source?.suspend()
            self.drain()
        }
        source = watcher
        watcher.activate()
    }
}
