import Darwin

nonisolated protocol SessionOutput: Sendable {
    func consume(_ bytes: UnsafeRawBufferPointer)
    func fail(_ code: Int32)
    func install(_ input: SessionInput, on writer: SessionWriter)
}

/// Live resources of a session, accessed only on its worker's control queue.
/// The UI shares the PTY for foreground process and tty-name lookups.
nonisolated final class SessionRuntime {
    enum StartupError: Int32, Error {
        case invalid = 1, inputMissing, inputFailed, openPTY, forkFailed, nonblocking
    }

    private let pty: SessionPTY
    private let reader: SessionReader
    private(set) var writer: SessionWriter?
    private let descriptor: Int32
    private(set) var focused = true
    private var previousFlags = tcflag_t(ICANON | ECHO)

    init(pty: SessionPTY, request: SessionSpawn, output: any SessionOutput,
         input: SessionInput?, worker: SessionWorker) throws(StartupError) {
        guard let argv = request.argv, let envp = request.envp, let path = request.searchPath else { throw .invalid }
        if let input {
            switch input.prepare() {
            case 0: break
            case ENOENT: throw .inputMissing
            default: throw .inputFailed
            }
        }
        let command = SessionProcess.Command(argv: argv, envp: envp, cwd: request.cwd, searchPath: path,
            limits: ApplicationProcess.inheritedLimits)
        var descriptor: Int32 = -1
        let pid = SessionProcess.startConfigured(pty: pty, size: request.size, command: command,
                                                  shell: request.shellExpression, control: &descriptor)
        guard pid > 0 else { throw pid == 0 ? .openPTY : .forkFailed }
        guard let writer = SessionWriter(descriptor: descriptor),
              let reader = SessionReader.start(fd: descriptor, consume: output.consume, fail: output.fail) else {
            SessionProcess.reap(pid)
            pty.close()
            throw .nonblocking
        }
        self.pty = pty
        self.reader = reader
        self.writer = writer
        self.descriptor = descriptor
        if let input { output.install(input, on: writer) }
        worker.watch(pid)
    }

    func focus(_ value: Bool) { focused = value }

    func changedPasswordMode() -> Bool? {
        var attributes = termios()
        let mask = tcflag_t(ICANON | ECHO)
        let flags = tcgetattr(descriptor, &attributes) == 0 ? attributes.c_lflag & mask : mask
        guard flags != previousFlags else { return nil }
        previousFlags = flags
        return flags == tcflag_t(ICANON)
    }

    func stopWrites() {
        writer?.stopAndJoin()
        writer = nil
    }

    func close() {
        reader.stopAndJoin()
        stopWrites()
        pty.close()
    }
}
