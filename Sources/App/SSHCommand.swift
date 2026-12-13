import Foundation

nonisolated struct SSHCommand {
    private static let usage = """
    Usage: mistty +ssh [flags] [--] <ssh args...>

    Flags:
      --forward-env[=bool]  Send Mistty env vars to the remote. Default: true.
      --terminfo[=bool]     Install xterm-ghostty terminfo on first connect. Default: true.
      --cache[=bool]        Use the terminfo install cache. Default: true.
      --ssh=<path>          Path to the ssh binary. Default: first `ssh` on PATH.
      --verbose             Print +ssh status lines to stderr.
      --help                Show full help.

    ssh flags and the destination go after +ssh's own flags (or after `--`).

    """
    private var client = Data("ssh".utf8)
    private var arguments: [Data] = []
    private var forward = true, terminfo = true, cache = true, verbose = false
    private var diagnostics: [Data] = []
    private var help = false

    init(_ raw: [Data]) {
        var forwarding = false
        for arg in raw {
            if forwarding { arguments.append(arg); continue }
            if arg.elementsEqual("--".utf8) { forwarding = true; continue }
            guard arg.starts(with: "--".utf8) else { arguments.append(arg); forwarding = true; continue }
            if arg.elementsEqual("--help".utf8) { help = true; break }
            let separator = arg.firstIndex(of: 61)
            let key = Data(arg[2..<(separator ?? arg.endIndex)])
            let name = String(bytes: key, encoding: .utf8)
            let value = separator.map { Data(arg.suffix(from: $0 + 1)) }
            if name == "ssh", let value {
                client = value.isEmpty ? Data("ssh".utf8) : value
                continue
            }
            guard let name, ["forward-env", "terminfo", "cache", "verbose"].contains(name) else { diagnostics.append(key); continue }
            let setting: Bool
            switch value.map({ String(bytes: $0, encoding: .utf8) ?? "�" }) {
            case nil, "1", "t", "T", "true": setting = true
            case "": setting = name != "verbose"
            case "0", "f", "F", "false": setting = false
            default: diagnostics.append(key); continue
            }
            switch name {
            case "forward-env": forward = setting
            case "terminfo": terminfo = setting
            case "cache": cache = setting
            default: verbose = setting
            }
        }
    }

    /// Read the shell's bytes directly, including arguments outside UTF-8.
    static var processArguments: [Data] {
        (1..<Int(CommandLine.argc)).compactMap { index in
            guard let bytes = CommandLine.unsafeArgv[index], bytes.pointee != 43 else { return nil }
            return Data(bytes: bytes, count: strlen(bytes))
        }
    }

    func run(source: Data, version: String, showHelp: () throws -> Int32) throws -> Int32 {
        if help { return try showHelp() }
        if !diagnostics.isEmpty {
            for key in diagnostics {
                var message = Data("Error: unknown flag `--".utf8)
                message.append(key)
                message.append(contentsOf: "`.\n".utf8)
                try? FileHandle.standardError.write(contentsOf: message)
            }
            emit("\n" + Self.usage)
            return 2
        }
        guard !arguments.isEmpty else { emit("Error: no ssh arguments provided.\n\n" + Self.usage); return 2 }
        let store = SSHCacheStorage.current
        let version = Data(version.utf8)
        var term = "xterm-256color"
        var record: String?
        if terminfo {
            if let dest = resolve() {
                var hit = false
                if cache {
                    do { hit = try store.contains(dest, version: version) } catch let failure as SSHCacheStorage.Failure {
                        if failure.code != SSHCacheStorage.Failure.invalid.code && failure.code != EAGAIN {
                            emit("Warning: unable to read the cache '\(store.path)': \(failure.name)\n")
                        }
                    }
                }
                if hit {
                    note("dest: \(dest) (cached, skipping install)")
                    term = "xterm-ghostty"
                } else {
                    note("dest: \(dest) (\(cache ? "not cached" : "cache disabled"), will install)")
                    emit("Setting up xterm-ghostty terminfo on \(dest)...\n")
                    if install(source) {
                        term = "xterm-ghostty"
                        if cache { record = dest }
                    } else { emit("Warning: failed to install terminfo: InstallFailed\n") }
                }
            } else { emit("Warning: could not resolve ssh destination; skipping terminfo install\n") }
        }
        let options = forward ? ["-o", "SendEnv=COLORTERM", "-o", "SendEnv=TERM_PROGRAM", "-o", "SendEnv=TERM_PROGRAM_VERSION"] : []
        let argv = [client] + options.map { Data($0.utf8) } + arguments
        logCommand(argv)
        let status: Int32
        do { status = try SSHClientProcess.run(argv, streams: .session(term: forward || terminfo ? term : nil)).status } catch let failure as SSHClientProcess.Failure {
            var message = Data("Error: failed to run ".utf8)
            message.append(client)
            message.append(contentsOf: ": \(failure.name)\n".utf8)
            try? FileHandle.standardError.write(contentsOf: message)
            return 1
        }
        note("exit: \(status)")
        if status == 0, let record {
            do {
                try store.add(record, version: version, timestamp: Int64(Date.now.timeIntervalSince1970))
                note("cache: wrote \(record)")
            } catch let failure as SSHCacheStorage.Failure {
                if failure.code == SSHCacheStorage.Failure.invalid.code || failure.code == EAGAIN {
                    note("cache: skipped \(record): \(failure.name)")
                } else { emit("Warning: unable to add '\(record)' to the cache '\(store.path)': \(failure.name)\n") }
            }
        }
        return status
    }

    private func resolve() -> String? {
        let argv = [client, Data("-G".utf8)] + arguments
        guard let result = try? SSHClientProcess.run(argv, streams: .resolve), result.status == 0 else { return nil }
        var user = "", host = ""
        for line in result.output.split(separator: 10) {
            guard let space = line.firstIndex(of: 32) else { continue }
            let key = line.prefix(upTo: space)
            if key.elementsEqual("user".utf8) { user = String(bytes: line.suffix(from: space + 1), encoding: .utf8) ?? "�" }
            if key.elementsEqual("hostname".utf8) { host = String(bytes: line.suffix(from: space + 1), encoding: .utf8) ?? "�" }
            if !user.isEmpty && !host.isEmpty { return "\(user)@\(host)" }
        }
        return nil
    }

    private func install(_ source: Data) -> Bool {
        let env = ProcessInfo.processInfo.environment
        var directory = env["TMPDIR"] ?? env["TMP"] ?? "/tmp"
        while directory.last == "/" { directory.removeLast() }
        let random = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) }).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let control = ["-o", "ControlMaster=yes", "-o", "ControlPersist=no", "-o", "ControlPath=\(directory)/mistty-ssh-\(random)"]
        let script = verbose ? "sh -c 'tic -x -o ~/.terminfo - && infocmp -x xterm-ghostty >/dev/null'"
            : "sh -c 'tic -x -o ~/.terminfo - 2>/dev/null && infocmp -x xterm-ghostty >/dev/null 2>&1'"
        let argv = [client] + control.map { Data($0.utf8) } + arguments + [Data(script.utf8)]
        logCommand(argv)
        return (try? SSHClientProcess.run(argv, streams: .install(source)).status) == 0
    }

    private func emit(_ text: String) { try? FileHandle.standardError.write(contentsOf: Data(text.utf8)) }
    private func note(_ text: String) { if verbose { emit("+ssh: " + text + "\n") } }

    private func logCommand(_ argv: [Data]) {
        guard verbose else { return }
        var line = Data("+ssh: exec: ".utf8)
        for (index, arg) in argv.enumerated() {
            if index != 0 { line.append(32) }
            line.append(arg)
        }
        line.append(10)
        try? FileHandle.standardError.write(contentsOf: line)
    }
}
