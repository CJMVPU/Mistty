import Darwin
import Dispatch

/// Spawn preparation and child cleanup always run in the parent process.
nonisolated enum SessionProcess {
    // All borrowed pointers remain valid until fork returns in the parent.
    struct Command {
        let argv: UnsafePointer<UnsafePointer<CChar>?>
        let envp: UnsafePointer<UnsafePointer<CChar>?>
        let cwd: UnsafePointer<CChar>?
        let searchPath: UnsafePointer<CChar>
        let limits: rlimit?
    }

    static func startConfigured(pty: SessionPTY, size: winsize, command: Command, shell: Bool,
                                control: UnsafeMutablePointer<Int32>) -> pid_t {
        SessionLogin.withArguments(command.argv, shell: shell, account: .current()) { argv in
            let launch = Command(argv: argv, envp: command.envp, cwd: command.cwd, searchPath: command.searchPath,
                                 limits: command.limits)
            return start(pty: pty, size: size, command: launch, control: control)
        }
    }

    static func start(pty: SessionPTY, size: winsize, command: Command, control: UnsafeMutablePointer<Int32>) -> pid_t {
        guard let pair = pty.open(rows: size.ws_row, columns: size.ws_col, width: size.ws_xpixel, height: size.ws_ypixel)
        else { return 0 }
        defer { Darwin.close(pair.child) }
        var limits = command.limits ?? rlimit()
        let child = withUnsafePointer(to: &limits) {
            cghostty_fork_terminal(pair.control, pair.child, command.argv, command.envp, command.cwd,
                                   command.searchPath, command.limits == nil ? nil : $0)
        }
        guard child > 0 else {
            pty.close()
            return -1
        }
        control.pointee = pair.control
        return child
    }

    static func reap(_ pid: pid_t) {
        precondition(pid > 0)
        DispatchQueue.global().async { finish(pid) }
    }

    // Only the PID crosses into this worker. The caller has stopped its own
    // exit watcher before transferring responsibility for waitpid.
    private static func finish(_ pid: pid_t) {
        guard !alreadyReaped(pid) else { return }
        let queue = kqueue()
        if queue >= 0 {
            defer { Darwin.close(queue) }
            _ = fcntl(queue, F_SETFD, FD_CLOEXEC)
            var event = kevent(ident: UInt(pid), filter: Int16(EVFILT_PROC),
                               flags: UInt16(EV_ADD | EV_ONESHOT), fflags: UInt32(NOTE_EXIT), data: 0, udata: nil)
            let registered = kevent(queue, &event, 1, nil, 0, nil) == 0
            guard !alreadyReaped(pid) else { return }
            signalChild(pid, SIGHUP)
            if registered {
                let deadline = DispatchTime.now().uptimeNanoseconds + 250_000_000
                while true {
                    let now = DispatchTime.now().uptimeNanoseconds
                    guard now < deadline else { break }
                    var remaining = timespec(tv_sec: 0, tv_nsec: Int(deadline - now))
                    if kevent(queue, nil, 0, &event, 1, &remaining) >= 0 || errno != EINTR { break }
                }
            }
        }
        guard !alreadyReaped(pid) else { return }
        signalChild(pid, SIGKILL)
        while waitpid(pid, nil, 0) < 0 && errno == EINTR { continue }
    }

    private static func alreadyReaped(_ pid: pid_t) -> Bool {
        var result: pid_t
        repeat { result = waitpid(pid, nil, WNOHANG) } while result < 0 && errno == EINTR
        return result == pid || (result < 0 && errno == ECHILD)
    }

    private static func signalChild(_ pid: pid_t, _ signal: Int32) {
        // A newly forked child can still share our process group before setsid.
        _ = kill(getpgid(pid) == pid ? -pid : pid, signal)
    }
}
