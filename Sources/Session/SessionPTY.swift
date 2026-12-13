import Darwin
import Synchronization

/// Owns the controlling descriptor. The worker borrows it for I/O and takes
/// ownership of the child descriptor until it has spawned the command.
nonisolated final class SessionPTY: Sendable {
    private let descriptor = Mutex<Int32?>(nil)

    func open(rows: UInt16, columns: UInt16, width: UInt16, height: UInt16) -> (control: Int32, child: Int32)? {
        descriptor.withLock { current in
            guard current == nil else { return nil }
            var control: Int32 = -1
            var child: Int32 = -1
            var size = winsize(ws_row: rows, ws_col: columns, ws_xpixel: width, ws_ypixel: height)
            guard openpty(&control, &child, nil, nil, &size) == 0 else { return nil }

            defer {
                if current == nil {
                    Darwin.close(control)
                    Darwin.close(child)
                }
            }
            // The intended child duplicates its end onto stdin/out/err before
            // exec. Other shells being launched concurrently must inherit neither.
            var attributes = termios()
            guard fcntl(control, F_SETFD, FD_CLOEXEC) == 0,
                  fcntl(child, F_SETFD, FD_CLOEXEC) == 0,
                  tcgetattr(control, &attributes) == 0 else { return nil }
            attributes.c_iflag |= tcflag_t(IUTF8)
            guard tcsetattr(control, TCSANOW, &attributes) == 0 else { return nil }

            current = control
            return (control, child)
        }
    }

    func close() {
        descriptor.withLock { current in
            if let current { Darwin.close(current) }
            current = nil
        }
    }

    func resize(_ size: winsize) -> Bool {
        descriptor.withLock { current in
            guard let current else { return true }
            var requested = size
            return ioctl(current, TIOCSWINSZ, &requested) == 0
        }
    }

    var foregroundPID: Int? {
        descriptor.withLock { current in
            guard let current else { return nil }
            let group = tcgetpgrp(current)
            return group > 0 ? Int(group) : nil
        }
    }

    var name: String? {
        descriptor.withLock { current in
            guard let current else { return nil }
            var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
            return buffer.withUnsafeMutableBufferPointer { name in
                guard let address = name.baseAddress,
                      ptsname_r(current, address, name.count) == 0 else { return nil }
                return String(validatingCString: address)
            }
        }
    }

    deinit { close() }
}

nonisolated extension SessionPTY {
    enum ResizeResult: Equatable {
        case committed, retry, ioctlFailed, invalid, outOfMemory, inconsistent
    }

    /// Notify the foreground process before committing the grid. A failed
    /// rollback or a partial reflow must stop the session, even on the first try.
    func resize(from previous: winsize, to requested: winsize, retry: Bool, reflow: () -> ResizeResult) -> ResizeResult {
        guard resize(requested) else { return .ioctlFailed }
        let result = reflow()
        if result == .committed { return result }
        guard resize(previous) else { return .ioctlFailed }
        return result == .outOfMemory && retry ? .retry : result
    }
}
