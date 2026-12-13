import Foundation

/// Exercise the same nonblocking writer and independent control queue used by a pane.
enum SessionWriterRegression {
    private static var now: UInt64 { DispatchTime.now().uptimeNanoseconds }

    static func run() throws {
        let environment = ProcessInfo.processInfo.environment
        if let size = environment["CGHOSTTY_PTY_PROBE_MIB"] {
            let mode = environment["CGHOSTTY_PTY_PROBE_MODE"] ?? "fast"
            guard let mib = Int(size), (1...32).contains(mib), ["fast", "slow", "paused"].contains(mode) else {
                throw ReplayError("Invalid PTY probe parameters")
            }
            try pressure(mib, mode: mode, measure: true)
        } else {
            try mailbox()
            try startup()
            try cancellation()
            try pressure(1, mode: "paused", measure: false)
        }
    }

    private static func withWriter(_ run: (SessionWriter, Int32) throws -> Void) throws {
        let pty = SessionPTY()
        guard let pair = pty.open(rows: 24, columns: 80, width: 640, height: 480) else { throw ReplayError("openpty") }
        defer { Darwin.close(pair.child); pty.close() }
        var attributes = termios()
        try check(tcgetattr(pair.child, &attributes) == 0 && attributes.c_iflag & tcflag_t(IUTF8) != 0, "PTY UTF-8")
        cfmakeraw(&attributes)
        let flags = fcntl(pair.child, F_GETFL)
        try check(tcsetattr(pair.child, TCSANOW, &attributes) == 0 && flags >= 0 &&
                  fcntl(pair.child, F_SETFL, flags | O_NONBLOCK) == 0, "PTY mode")
        guard let writer = SessionWriter(descriptor: pair.control) else { throw ReplayError("PTY writer") }
        defer { writer.stopAndJoin() }
        try run(writer, pair.child)
    }

    private static func drain(_ fd: Int32, _ writer: SessionWriter, expected: [UInt8], slow: Bool = false) throws {
        let deadline = now + 60_000_000_000
        var buffer = [UInt8](repeating: 0, count: 65536)
        var offset = 0
        while offset < expected.count {
            try check(now < deadline, "PTY drain timed out at \(offset)")
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, 1000)
            if ready == 0 || (ready < 0 && errno == EINTR) { continue }
            try check(ready == 1, "poll PTY")
            let limit = slow ? 4096 - offset % 4096 : buffer.count
            let count = Darwin.read(fd, &buffer, limit)
            if count < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            try check(count > 0 && count <= expected.count - offset, "unexpected PTY read \(count)")
            try check(buffer.prefix(count).elementsEqual(expected[offset..<(offset + count)]), "PTY mismatch at \(offset)")
            offset += count
            if slow && offset.isMultiple(of: 4096) { usleep(1000) }
        }
        while writer.queuedStorage().requests != 0 {
            try check(now < deadline, "pending PTY completion")
            usleep(100)
        }
        try check(writer.queuedStorage().bytes == 0, "retained PTY allocation")
    }

    private static func ticks() throws -> UInt64 {
        guard let worker = SessionWorker(messageSize: SessionIOCommands.stride) else { throw ReplayError("worker") }
        let ack = DispatchSemaphore(value: 0)
        defer { worker.stopAndJoin(); withExtendedLifetime(ack) {} }
        let started = worker.start(context: Unmanaged.passUnretained(ack).toOpaque(), consume: { context, _, _ in
            Unmanaged<DispatchSemaphore>.fromOpaque(context).takeUnretainedValue().signal()
        }, handler: { _, _ in })
        try check(started && ack.wait(timeout: .now() + 1) == .success, "control startup")
        var longest: UInt64 = 0
        for _ in 0..<50 {
            let start = now
            worker.notify()
            try check(ack.wait(timeout: .now() + 1) == .success, "control queue stalled")
            longest = max(longest, now - start)
            usleep(1000)
        }
        return longest
    }

    private static func pressure(_ mib: Int, mode: String, measure: Bool) throws {
        let bytes = (0..<(mib * 1024 * 1024)).map { UInt8($0 % 251) }
        try withWriter { writer, child in
            let start = now
            let submitted = bytes.withUnsafeBytes { writer.submitCopy($0, linefeed: false) }
            let enqueue = now - start
            try check(submitted, "enqueue PTY payload")
            let initial = writer.queuedStorage()
            let paused = mode == "paused"
            let longest = paused ? try ticks() : 0
            let pending = paused ? writer.queuedStorage().requests : 0
            try check(initial.requests == 1 && (!paused || pending == 1), "large PTY request split or lost")
            let begin = now
            try drain(child, writer, expected: bytes, slow: mode == "slow")
            let retained = writer.queuedStorage().bytes
            let duration = now - begin
            if measure {
                print("RESOURCE_METRIC pty_bytes=\(bytes.count) mode=\(mode) initial_requests=\(initial.requests)" +
                      " paused_requests=\(pending) write_allocated_bytes=\(initial.bytes) retained_bytes=\(retained)" +
                      " enqueue_ns=\(enqueue) drain_ns=\(duration) paused_loop_tick_max_ns=\(longest)")
            }
        }
    }

    private static func cancellation() throws {
        try withWriter { writer, _ in
            let done = DispatchSemaphore(value: 0)
            let bytes = [UInt8](repeating: 65, count: 1024 * 1024)
            try bytes.withUnsafeBytes { raw in
                defer { writer.stopAndJoin() }
                writer.submitBorrowed(raw) { done.signal() }
                try check(writer.queuedStorage().requests == 1, "expected blocked borrowed write")
                writer.stopAndJoin()
                writer.submitBorrowed(raw) { done.signal() }
                writer.stopAndJoin()
                for _ in 0..<2 { try check(done.wait(timeout: .now() + 1) == .success, "borrowed write leaked") }
                try check(done.wait(timeout: .now()) == .timedOut, "duplicate completion")
                try check(writer.queuedStorage().requests == 0, "closed writer retained requests")
            }
        }
    }

    private static func mailbox() throws {
        guard let queue = SessionMailbox(stride: MemoryLayout<Int>.stride) else { throw ReplayError("mailbox") }
        for index in 0..<SessionMailbox.capacity {
            var value = index
            let cost = index == 1 ? UInt(SessionMailbox.byteBudget + 1) : 1
            try check(queue.push(&value, cost: cost, wait: false), "mailbox fill")
        }
        var overflow = -1
        try check(!queue.push(&overflow, wait: false), "full mailbox")
        func take(_ expected: Range<Int>) throws {
            let count = queue.take(into: queue.delivery, limit: SessionMailbox.capacity)
            let values = UnsafeBufferPointer(start: queue.delivery.assumingMemoryBound(to: Int.self), count: count)
            try check(values.elementsEqual(expected), "mailbox FIFO \(expected)")
        }
        try take(0..<2)
        for index in 64...65 {
            var value = index
            try check(queue.push(&value, wait: false), "wrap mailbox")
        }
        try take(2..<34)
        try take(34..<66)
        queue.close()
        try check(!queue.push(&overflow, wait: true), "closed mailbox")
    }

    private static func startup() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        func appendPath(_ input: SessionInput) throws {
            try check(Array(file.path.utf8).withUnsafeBytes { input.append($0, isPath: true) }, "append path")
        }
        let missing = SessionInput()
        try appendPath(missing)
        try check(missing.prepare() == ENOENT, "missing input")
        let block = [UInt8](repeating: 120, count: SessionInput.chunkSize * 2 + 3)
        try Data(block).write(to: file)
        let input = SessionInput()
        try check([UInt8(0), 1].withUnsafeBytes { input.append($0, isPath: false) }, "literal")
        try appendPath(input)
        try check(input.prepare() == 0, "prepare startup input")
        try withWriter { writer, child in
            let fault = DispatchSemaphore(value: 0)
            defer { writer.stopAndJoin(); withExtendedLifetime(fault) {} }
            writer.install(input, context: Unmanaged.passUnretained(fault).toOpaque()) { context, _ in
                Unmanaged<DispatchSemaphore>.fromOpaque(context).takeUnretainedValue().signal()
            }
            let tail: [UInt8] = [13, 88, 13]
            for linefeed in [true, false] {
                try check(tail.withUnsafeBytes { writer.submitCopy($0, linefeed: linefeed) }, "linefeed write")
            }
            try drain(child, writer, expected: [0, 1] + block + [13, 10, 88, 13, 10] + tail)
            try check(fault.wait(timeout: .now()) == .timedOut, "input failure")
        }
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: UInt64(SessionInput.fileLimit + 1))
        try handle.close()
        let oversized = SessionInput()
        try appendPath(oversized)
        try check(oversized.prepare() == EFBIG, "input limit")
    }
}
