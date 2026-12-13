import Darwin
import Foundation

/// Runs the user's client in the current process group using original argument bytes.
nonisolated enum SSHClientProcess {
    enum Streams {
        case resolve
        case install(Data)
        case session(term: String?)
    }

    struct Result {
        let status: Int32
        let output: Data
    }

    struct Failure: Error {
        let code: Int32
        var name: String {
            switch code {
            case ENOENT: "FileNotFound"
            case ENOTDIR: "NotDir"
            case EACCES: "AccessDenied"
            case ENOEXEC, EBADEXEC, EBADARCH, EBADMACHO: "InvalidExe"
            case ENAMETOOLONG: "NameTooLong"
            case ELOOP: "SymLinkLoop"
            case E2BIG: "SystemResources"
            case ETXTBSY: "FileBusy"
            default: "Unexpected"
            }
        }
    }

    static func run(_ argv: [Data], streams: Streams) throws -> Result {
        var actions: posix_spawn_file_actions_t?
        func check(_ rc: Int32) throws { if rc != 0 { throw Failure(code: rc) } }
        try check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        var input: Pipe?, output: Pipe?, errors: Pipe?
        func connect(_ pipe: Pipe, to descriptor: Int32, readEnd: Bool) throws {
            let read = pipe.fileHandleForReading.fileDescriptor
            let write = pipe.fileHandleForWriting.fileDescriptor
            try check(posix_spawn_file_actions_adddup2(&actions, readEnd ? read : write, descriptor))
            if read != descriptor { try check(posix_spawn_file_actions_addclose(&actions, read)) }
            if write != descriptor { try check(posix_spawn_file_actions_addclose(&actions, write)) }
        }
        var term: String?
        switch streams {
        case .resolve:
            let out = Pipe(), err = Pipe()
            output = out
            errors = err
            try check(posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0))
            try connect(out, to: STDOUT_FILENO, readEnd: false)
            try connect(err, to: STDERR_FILENO, readEnd: false)
        case .install:
            let pipe = Pipe()
            input = pipe
            try connect(pipe, to: STDIN_FILENO, readEnd: true)
            try check(posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0))
        case .session(let value): term = value
        }

        let pid = try spawn(argv, term: term, actions: &actions)
        // The probe emits both stdout and stderr. Drain them concurrently even
        // when stderr is discarded, so either pipe may exceed kernel capacity.
        let stderrDone = DispatchGroup()
        if let errors {
            try? errors.fileHandleForWriting.close()
            stderrDone.enter()
            DispatchQueue.global().async {
                defer { stderrDone.leave() }
                while let chunk = try? errors.fileHandleForReading.read(upToCount: 8192), !chunk.isEmpty {}
            }
        }
        if case let .install(source) = streams, let input {
            try? input.fileHandleForReading.close()
            try? input.fileHandleForWriting.write(contentsOf: source)
            try? input.fileHandleForWriting.close()
        }
        var captured = Data()
        if let output {
            try? output.fileHandleForWriting.close()
            captured = (try? output.fileHandleForReading.readToEnd()) ?? Data()
        }
        var status: Int32 = 0
        var waited: pid_t
        repeat { waited = waitpid(pid, &status, 0) } while waited < 0 && errno == EINTR
        stderrDone.wait()
        guard waited == pid else { throw Failure(code: errno) }
        let signal = status & 0x7f
        return Result(status: signal == 0 ? (status >> 8) & 255 : (signal == 127 ? 1 : 128 + signal), output: captured)
    }

    private static func spawn(_ argv: [Data], term: String?, actions: inout posix_spawn_file_actions_t?) throws -> pid_t {
        // The app ignores SIGPIPE while feeding terminfo. Command-line clients
        // need the normal Unix disposition without changing the parent's signals.
        var attributes: posix_spawnattr_t?
        var rc = posix_spawnattr_init(&attributes)
        guard rc == 0 else { throw Failure(code: rc) }
        defer { posix_spawnattr_destroy(&attributes) }
        var signals = sigset_t()
        sigemptyset(&signals)
        sigaddset(&signals, SIGPIPE)
        rc = posix_spawnattr_setsigdefault(&attributes, &signals)
        guard rc == 0 else { throw Failure(code: rc) }
        rc = posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGDEF))
        guard rc == 0 else { throw Failure(code: rc) }
        var pid: pid_t = 0
        var bytes: [UInt8] = []
        var offsets: [Int] = []
        for arg in argv {
            offsets.append(bytes.count)
            bytes.append(contentsOf: arg)
            bytes.append(0)
        }
        rc = bytes.withUnsafeMutableBytes { raw in
            let base = raw.baseAddress!.assumingMemoryBound(to: CChar.self)
            let args = offsets.map { Optional(base + $0) } + [nil]
            func launch(_ environment: UnsafePointer<UnsafeMutablePointer<CChar>?>) -> Int32 {
                func spawn(_ path: UnsafePointer<CChar>) -> Int32 { posix_spawn(&pid, path, &actions, &attributes, args, environment) }
                if argv[0].contains(47) { return spawn(base) }
                // posix_spawnp retries an executable text file with /bin/sh. The
                // wrapped client must instead return its original exec error.
                let path = getenv("PATH").map { Data(bytes: $0, count: strlen($0)) } ?? Data("/usr/local/bin:/bin/:/usr/bin".utf8)
                var denied = false
                var rc = ENOENT
                for directory in path.split(separator: 58) {
                    guard directory.count + argv[0].count + 2 <= PATH_MAX else { return ENAMETOOLONG }
                    var candidate = Data(directory)
                    candidate.append(47)
                    candidate.append(argv[0])
                    candidate.append(0)
                    rc = candidate.withUnsafeBytes { spawn($0.baseAddress!.assumingMemoryBound(to: CChar.self)) }
                    switch rc {
                    case EACCES: denied = true
                    case ENOTDIR, ENOENT: break
                    default: return rc
                    }
                }
                return denied ? EACCES : rc
            }
            guard let term else { return launch(UnsafePointer(environ)) }
            return ("TERM=" + term).withCString { replacement in
                var env: [UnsafeMutablePointer<CChar>?] = []
                var cursor = environ
                while let item = cursor.pointee {
                    if strncmp(item, "TERM=", 5) != 0 { env.append(item) }
                    cursor += 1
                }
                env.append(UnsafeMutablePointer(mutating: replacement))
                env.append(nil)
                return launch(env)
            }
        }
        guard rc == 0 else { throw Failure(code: rc) }
        return pid
    }

}
