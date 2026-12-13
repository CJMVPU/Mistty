import Darwin
import Foundation
import Synchronization
import Testing
@testable import Ghostty

struct SessionProcessTests {
    private func launch(_ arguments: [String], env: [String] = [], cwd: String? = nil,
                        path: String = "/usr/bin:/bin", limits: rlimit? = nil, configuredShell: Bool? = nil) throws -> (SessionPTY, pid_t, Int32) {
        let terminal = SessionPTY()
        var control: Int32 = -1
        let pid = arguments.withCStrings { args in
            env.withCStrings { environment in
                cwd.withCString { cwd in
                    path.withCString { path in
                        (args + [nil]).withUnsafeBufferPointer { argv in
                            (environment + [nil]).withUnsafeBufferPointer { envp in
                                let command = SessionProcess.Command(argv: argv.baseAddress!, envp: envp.baseAddress!,
                                                                     cwd: cwd, searchPath: path, limits: limits)
                                let size = winsize(ws_row: 24, ws_col: 80, ws_xpixel: 640, ws_ypixel: 480)
                                if let configuredShell {
                                    return SessionProcess.startConfigured(pty: terminal, size: size, command: command,
                                                                          shell: configuredShell, control: &control)
                                }
                                return SessionProcess.start(pty: terminal, size: size, command: command, control: &control)
                            }
                        }
                    }
                }
            }
        }
        try #require(pid > 0 && control >= 0)
        return (terminal, pid, control)
    }

    private func readOutput(_ descriptor: Int32, until marker: String? = nil) throws -> String {
        let deadline = ContinuousClock.now + .seconds(5)
        var bytes: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 1024)
        var pollFD = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        while marker.map({ !(String(bytes: bytes, encoding: .utf8) ?? "").contains($0) }) ?? true {
            try #require(ContinuousClock.now < deadline, "Timed out reading child PTY")
            let result = poll(&pollFD, 1, 100)
            if result < 0 && errno == EINTR { continue }
            try #require(result >= 0)
            if result == 0 { continue }
            let count = read(descriptor, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            if count == 0 || (count == -1 && errno == EIO) { break }
            try #require(count > 0)
            bytes.append(contentsOf: buffer.prefix(count))
        }
        return try #require(String(bytes: bytes, encoding: .utf8))
    }

    @Test func loginPreservesShellExpressionsDirectArgumentsAndMissingAccountFallbacks() {
        func arguments(_ command: [String], shell: Bool, account: SessionLogin.Account?) -> [String] {
            command.withCStrings { strings in
                (strings + [nil]).withUnsafeBufferPointer { input in
                    SessionLogin.withArguments(input.baseAddress!, shell: shell, account: account) { result in
                        var output: [String] = []
                        var argument = result
                        while let current = argument.pointee { output.append(String(cString: current)); argument += 1 }
                        return output
                    }
                }
            }
        }
        let normal = SessionLogin.Account(username: Array("testuser".utf8CString), hush: false)
        let quiet = SessionLogin.Account(username: normal.username, hush: true)
        let expr = "foo 'two words' \"$HOME\""
        #expect(arguments([expr], shell: true, account: normal) == [
            "/usr/bin/login", "-flp", "testuser", "/bin/bash", "--noprofile", "--norc", "-c", "exec -l " + expr])
        #expect(arguments(["foo", "two words"], shell: false, account: quiet) == [
            "/usr/bin/login", "-q", "-flp", "testuser", "foo", "two words"])
        #expect(arguments([], shell: false, account: quiet) == ["/bin/sh"])
        #expect(arguments([expr], shell: true, account: nil) == ["/bin/sh", "-c", expr])
        #expect(arguments(["foo", "two words"], shell: false, account: nil) == ["foo", "two words"])
    }

    @Test(arguments: [false, true])
    func configuredLoginStartsInRequestedDirectoryAndPreservesArguments(shell: Bool) throws {
        let script = #"printf '<%s>:%s:%s' "$1" "$MARK" "$(pwd -P)""#
        let arguments = shell ? [#"/bin/sh -c 'printf "<%s>:%s:%s" "$1" "$MARK" "$(pwd -P)"' sh "two words""#]
            : ["/bin/sh", "-c", script, "sh", "two words"]
        let (pty, pid, control) = try launch(arguments, env: ["MARK=visible", "PATH=/bin:/usr/bin"],
                                             cwd: "/private/tmp", configuredShell: shell)
        defer { pty.close() }
        let output = try readOutput(control)
        var status: Int32 = 0
        #expect(waitpid(pid, &status, 0) == pid)
        #expect(status == 0)
        #expect(output.contains("<two words>:visible:/private/tmp"))
    }

    @Test func workerAllocatesOneQueueForThePreparedMessageLayout() throws {
        let worker = SessionWorker()
        #expect(!worker.prepareMailbox(messageSize: .max))
        #expect(worker.mailbox == nil)
        #expect(worker.prepareMailbox(messageSize: MemoryLayout<Int>.stride))
        let mailbox = try #require(worker.mailbox)
        #expect(!worker.prepareMailbox(messageSize: MemoryLayout<UInt8>.stride))
        #expect(worker.mailbox === mailbox && mailbox.stride == MemoryLayout<Int>.stride)
        worker.stopAndJoin()
        #expect(!worker.prepareMailbox(messageSize: MemoryLayout<Int>.stride))
    }

    @Test(arguments: [false, true])
    func workerReapsImmediateExitAndPersistsItWithAFullMailbox(signal: Bool) throws {
        let script = signal ? "kill -TERM $$" : "exit 17"
        let (pty, pid, _) = try launch(["/bin/sh", "-c", script])
        defer { pty.close() }
        var info = siginfo_t()
        try #require(waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) == 0)
        let worker = try #require(SessionWorker(messageSize: MemoryLayout<Int>.size))
        let mailbox = try #require(worker.mailbox)
        let context = WorkerExit(worker: worker, pid: pid)
        var message = 42
        for _ in 0..<SessionMailbox.capacity {
            let accepted = withUnsafePointer(to: &message) { mailbox.push($0, wait: false) }
            #expect(accepted)
        }
        worker.start(context: Unmanaged.passUnretained(context).toOpaque()) { ptr, kind in
            let state = Unmanaged<WorkerExit>.fromOpaque(ptr).takeUnretainedValue()
            switch SessionWorker.Event(rawValue: kind) {
            case .start: state.worker.watch(state.pid)
            case .childExit: state.exit.signal()
            default: break
            }
        }
        defer { worker.stopAndJoin(); withExtendedLifetime(context) {} }
        try #require(context.exit.wait(timeout: .now() + 3) == .success)
        #expect(mailbox.pending == SessionMailbox.capacity)
        let exit = try #require(worker.takeExit())
        #expect(exit.code == (signal ? 0 : 17))
        #expect(worker.takeExit() == nil)
        #expect(waitpid(pid, nil, WNOHANG) == -1 && errno == ECHILD)
    }

    private final class WorkerExit: @unchecked Sendable {
        let worker: SessionWorker
        let pid: pid_t
        let exit = DispatchSemaphore(value: 0)
        nonisolated init(worker: SessionWorker, pid: pid_t) { self.worker = worker; self.pid = pid }
    }

    @Test func childInheritsLaunchInputsAndHasAControllingTerminal() throws {
        let directory = try #require(realpath(NSTemporaryDirectory(), nil))
        defer { free(directory) }
        let cwd = String(cString: directory)
        let script = #": </dev/tty && test -t 0 && test -t 1 && test -t 2 && printf "child:%s:%s:%s:%s" "$1" "$MARK" "$(pwd -P)" "$(ulimit -n)"; exit 7"#
        var original = rlimit()
        try #require(getrlimit(RLIMIT_NOFILE, &original) == 0)
        let soft = min(original.rlim_cur, 96)
        let (pty, pid, control) = try launch(["sh", "-c", script, "sh", "two words"], env: ["MARK=hello"],
                                             cwd: cwd, limits: rlimit(rlim_cur: soft, rlim_max: original.rlim_max))
        defer { pty.close() }
        let output = try readOutput(control)
        var status: Int32 = 0
        #expect(waitpid(pid, &status, 0) == pid)
        #expect(status == (7 << 8))
        #expect(output.contains("child:two words:hello:\(cwd):\(soft)"))
    }

    @Test func readerDeliversLargeShellOutputInOrderAndDrainsTheFinalBatch() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let payload = Data(String(repeating: "0123456789abcdef", count: 131_072).utf8)
        try payload.write(to: path)
        defer { try? FileManager.default.removeItem(at: path) }
        let expected = payload + Data("tail".utf8)
        let (pty, pid, control) = try launch(["/bin/sh", "-c", #"/bin/cat "$1"; printf tail"#, "sh", path.path])
        defer { pty.close() }
        let captured = Mutex(Data())
        let sizes = Mutex([Int]())
        let failures = Mutex([Int32]())
        let done = DispatchSemaphore(value: 0)
        let candidate = SessionReader.start(fd: control, consume: { bytes in
            sizes.withLock { $0.append(bytes.count) }
            let size = captured.withLock { data in
                data.append(contentsOf: bytes)
                return data.count
            }
            if size >= expected.count { done.signal() }
        }, fail: { code in failures.withLock { $0.append(code) }; done.signal() })
        let reader = try #require(candidate)
        let completed = done.wait(timeout: .now() + 10)
        reader.stopAndJoin()
        #expect(completed == .success)
        let matches = captured.withLock { $0 == expected }
        #expect(matches)
        #expect(sizes.withLock { !$0.isEmpty && $0.allSatisfy { (1...65_536).contains($0) } })
        #expect(failures.withLock { $0.isEmpty })
        if completed != .success { _ = kill(pid, SIGKILL); pty.close() }
        #expect(waitpid(pid, nil, 0) == pid)
    }

    @Test func rawShellEchoesInteractiveKeysAndLargePasteUnderBidirectionalPressure() throws {
        let (pty, pid, control) = try launch(["/bin/sh", "-c", "/bin/stty raw -echo; printf ready; exec /bin/cat"])
        defer { SessionProcess.reap(pid); pty.close() }
        // Wait for raw mode before sending binary input. The child acknowledges
        // each interactive byte while remaining alive to accept the full paste.
        let captured = Mutex(Data())
        let changed = DispatchSemaphore(value: 0)
        let candidate = SessionReader.start(fd: control, consume: { bytes in
            captured.withLock { $0.append(contentsOf: bytes) }
            changed.signal()
        }, fail: { code in Issue.record("Unexpected PTY read error \(code)") })
        let reader = try #require(candidate)
        defer { reader.stopAndJoin() }
        let writer = try #require(SessionWriter(descriptor: control))
        defer { writer.stopAndJoin() }

        func awaitBytes(_ size: Int) -> Bool {
            let deadline = DispatchTime.now() + 10
            while captured.withLock({ $0.count }) < size {
                if changed.wait(timeout: deadline) == .timedOut { return false }
            }
            return true
        }

        var expected = Data("ready".utf8)
        try #require(awaitBytes(expected.count))
        let completion = DispatchSemaphore(value: 0)
        let pattern = Data((0...255).map(UInt8.init))
        var paste = Data()
        for _ in 0..<8192 { paste.append(pattern) }
        for frame in [Data([0x1B]), paste, Data("tail".utf8)] {
            let wrote = frame.withUnsafeBytes { bytes in
                writer.submit(bytes, token: Unmanaged.passUnretained(completion).toOpaque()) { token, error in
                    if error != 0 { Issue.record("Unexpected PTY write error \(error)") }
                    Unmanaged<DispatchSemaphore>.fromOpaque(token).takeUnretainedValue().signal()
                }
                if completion.wait(timeout: .now() + 10) == .success { return true }
                writer.stopAndJoin()
                return false
            }
            try #require(wrote)
            expected.append(frame)
            try #require(awaitBytes(expected.count))
        }
        let matches = captured.withLock { $0 == expected }
        #expect(matches)
    }

    @Test func closeJoinsABlockedConsumerUnderContinuousOutput() throws {
        let (pty, pid, control) = try launch(["/usr/bin/yes"])
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let stopped = DispatchSemaphore(value: 0)
        let received = Mutex(0)
        let candidate = SessionReader.start(fd: control, consume: { bytes in
            let first = received.withLock { count in
                let first = count == 0
                count += bytes.count
                return first
            }
            if first { entered.signal(); release.wait() }
        }, fail: { code in Issue.record("Unexpected PTY read error \(code)") })
        let reader = try #require(candidate)
        defer { pty.close() }
        #expect(entered.wait(timeout: .now() + 5) == .success)
        SessionProcess.reap(pid)
        DispatchQueue.global().async {
            reader.stopAndJoin()
            stopped.signal()
        }
        #expect(stopped.wait(timeout: .now() + .milliseconds(30)) == .timedOut)
        release.signal()
        try #require(stopped.wait(timeout: .now() + 5) == .success)
        let final = received.withLock { $0 }
        reader.stopAndJoin()
        #expect(received.withLock { $0 } == final)
        // At most four 64 KiB slots can be in flight while the first blocks.
        #expect(final > 0 && final <= 4 * 65_536)
    }

    @Test func failedExecWritesIntoTerminalAndExits() throws {
        let (pty, pid, control) = try launch(["no-such-mistty-command"], path: "/nonexistent:")
        defer { pty.close() }
        let output = try readOutput(control)
        var status: Int32 = 0
        #expect(waitpid(pid, &status, 0) == pid)
        #expect(status == (1 << 8))
        #expect(output.contains("Requested executable not found"))
    }

    @Test(arguments: [false, true])
    func reaperFinishesCooperativeAndStubbornChildren(ignoreHangup: Bool) async throws {
        let script = (ignoreHangup ? "trap '' HUP; " : "") + "printf ready; exec /bin/sleep 20"
        let (pty, pid, control) = try launch(["/bin/sh", "-c", script])
        defer { pty.close() }
        _ = try readOutput(control, until: "ready")
        try #require(pty.foregroundPID == Int(pid))
        let before = ContinuousClock.now
        SessionProcess.reap(pid)
        #expect(ContinuousClock.now - before < .milliseconds(200))
        try await waitUntilReaped(pid)
    }

    @Test func closingBeforeSetsidKeepsTheParentProcessGroupAlive() async throws {
        var pid: pid_t = 0
        let result = ["/bin/sleep", "20"].withCStrings { strings in
            let arguments = (strings + [nil]).map { UnsafeMutablePointer(mutating: $0) }
            return arguments.withUnsafeBufferPointer {
                posix_spawn(&pid, "/bin/sleep", nil, nil, $0.baseAddress!, environ)
            }
        }
        try #require(result == 0 && pid > 0)
        try #require(getpgid(pid) == getpgrp())
        SessionProcess.reap(pid)
        try await waitUntilReaped(pid)
    }

    private func waitUntilReaped(_ pid: pid_t) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while kill(pid, 0) == 0 {
            try #require(ContinuousClock.now < deadline, "Native reaper left child \(pid) alive")
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(waitpid(pid, nil, WNOHANG) == -1 && errno == ECHILD)
    }
}
