import Darwin
import Foundation

nonisolated enum SessionShell: Int32 {
    case bash = 1, elvish, fish, nushell, zsh

    static func detect(_ executable: [UInt8]) -> Self? {
        guard let name = executable.split(separator: UInt8(ascii: "/")).last else { return nil }
        switch String(validating: name, as: UTF8.self) {
        case "bash": return executable.elementsEqual("/bin/bash".utf8) ? nil : .bash
        case "elvish": return .elvish
        case "fish": return .fish
        case "nu": return .nushell
        case "zsh": return .zsh
        default: return nil
        }
    }
}

nonisolated private struct ShellIntegration {
    typealias Bytes = [UInt8]
    typealias Failure = SessionEnvironment.Failure
    enum Command { case unchanged, shell(Bytes) }

    let environment: SessionEnvironment
    let resources: Bytes
    let processEnvironment: UnsafePointer<UnsafePointer<CChar>?>?

    // Resolve Bash history from the process environment captured by the app,
    // independently of the environment configured for this particular child.
    private func home() throws -> Bytes {
        var pointer = processEnvironment
        var result: Bytes?
        while let entry = pointer?.pointee {
            if strncmp(entry, "HOME=", 5) == 0 {
                result = Array(UnsafeRawBufferPointer(start: entry + 5, count: strlen(entry + 5)))
            }
            pointer = pointer?.advanced(by: 1)
        }
        let bytes = result ?? Bytes(FileManager.default.homeDirectoryForCurrentUser.path.utf8)
        guard bytes.count <= 1024 else { throw Failure.home }
        return bytes
    }

    private func resource(_ suffix: String, directory: Bool) throws -> Bytes? {
        let path = resources + suffix.utf8
        guard path.count <= PATH_MAX else { throw Failure.pathLength }
        let fd = (path + [0]).withUnsafeBytes {
            open($0.baseAddress!.assumingMemoryBound(to: CChar.self), O_RDONLY | O_CLOEXEC | (directory ? O_DIRECTORY : 0))
        }
        guard fd >= 0 else { return nil }
        Darwin.close(fd)
        return path
    }

    private func setupXDG() throws -> Bool {
        guard let path = try resource("/shell-integration", directory: true) else { return false }
        environment.set("GHOSTTY_SHELL_INTEGRATION_XDG_DIR", path)
        let existing = environment.get("XDG_DATA_DIRS") ?? Bytes("/usr/local/share:/usr/share".utf8)
        environment.set("XDG_DATA_DIRS", existing.isEmpty ? path : path + [UInt8(ascii: ":")] + existing)
        return true
    }

    func setup(_ shell: SessionShell, arguments: [Bytes]) throws -> Command? {
        switch shell {
        case .zsh:
            if let previous = environment.get("ZDOTDIR") { environment.set("GHOSTTY_ZSH_ZDOTDIR", previous) }
            guard let path = try resource("/shell-integration/zsh", directory: true) else { return nil }
            environment.set("ZDOTDIR", path)
            return .unchanged
        case .elvish, .fish:
            return try setupXDG() ? .unchanged : nil
        case .nushell:
            // Nu's vendor module remains discoverable even in noninteractive mode.
            guard try setupXDG() else { return nil }
            return try rewrite(arguments, for: shell)
        case .bash:
            return try rewrite(arguments, for: shell)
        }
    }

    private func rewrite(_ arguments: [Bytes], for shell: SessionShell) throws -> Command? {
        guard let executable = arguments.first else { return nil }
        var output = [executable, Bytes((shell == .bash ? "--posix" : "--execute 'use ghostty *'").utf8)]
        var inject = Bytes("1".utf8)
        var rcfile: Bytes?
        var options = arguments.dropFirst().makeIterator()
        while let arg = options.next() {
            // Decode for matching ASCII option names only. Forward original bytes.
            let flag = String(validating: arg, as: UTF8.self)
            if flag == "-" || flag == "--" {
                output.append(arg)
                while let rest = options.next() { output.append(rest) }
                break
            }
            if arg.count > 1 && arg[0] == 45 && arg[1] != 45 && arg.contains(UInt8(ascii: "c")) { return nil }
            if shell == .bash {
                switch flag {
                case "--posix": return nil
                case "--norc", "--noprofile":
                    inject += [32] + arg
                    guard inject.count <= 32 else { throw Failure.optionsLength }
                    continue
                case "--rcfile", "--init-file": rcfile = options.next(); continue
                default: break
                }
            } else if flag == "--command" || flag == "--lsp" { return nil }
            output.append(arg)
        }
        if shell == .bash {
            guard try setupBash(inject, rcfile: rcfile) else { return nil }
        }
        return .shell(Array(output.filter { !$0.isEmpty }.joined(separator: [32])))
    }

    private func setupBash(_ inject: Bytes, rcfile: Bytes?) throws -> Bool {
        if let previous = environment.get("ENV") { environment.set("GHOSTTY_BASH_ENV", previous) }
        guard let path = try resource("/shell-integration/bash/ghostty.bash", directory: false) else {
            environment.remove("GHOSTTY_BASH_ENV", ordered: false)
            return false
        }
        environment.set("ENV", path)
        environment.set("GHOSTTY_BASH_INJECT", inject)
        if let rcfile { environment.set("GHOSTTY_BASH_RCFILE", rcfile) }
        if environment.get("HISTFILE") == nil {
            let path = try home() + "/.bash_history".utf8
            guard path.count <= PATH_MAX else { throw Failure.pathLength }
            environment.set("HISTFILE", path)
            environment.set("GHOSTTY_BASH_UNEXPORT_HISTFILE", [49])
        }
        return true
    }
}

nonisolated extension SessionEnvironment {
    func integrate(_ request: SessionCommandConfig, arguments invocation: SessionArguments) throws -> (shell: Int32, command: Field?) {
        guard request.shell >= 0 else { return (-1, nil) }
        guard let resources = request.resources.value else { return (-2, nil) }
        let arguments = invocation.integrationTokens
        guard let shell = SessionShell(rawValue: request.shell) ?? arguments.first.flatMap(SessionShell.detect) else { return (0, nil) }
        let recipe = ShellIntegration(environment: self, resources: resources, processEnvironment: request.processEnvironment)
        switch try recipe.setup(shell, arguments: arguments) {
        case nil: return (0, nil)
        case .unchanged: return (shell.rawValue, nil)
        case .shell(let bytes): return (shell.rawValue, bytes)
        }
    }
}
