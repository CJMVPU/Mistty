import Foundation

enum SessionLaunchRegression {
    private static func field(_ value: StaticString) -> SessionBytes {
        .init(bytes: value.utf8Start, count: value.utf8CodeUnitCount)
    }

    static func run() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let integration = root.appendingPathComponent("shell-integration")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: integration.appendingPathComponent("bash"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: integration.appendingPathComponent("zsh"), withIntermediateDirectories: true)
        try Data().write(to: integration.appendingPathComponent("bash/ghostty.bash"))
        try Array(root.path.utf8).withUnsafeBufferPointer { path in
            var config = SessionCommandConfig()
            config.resources = .init(bytes: path.baseAddress, count: path.count)
            config.terminal = field("xterm-ghostty")
            config.version = field("1.0")
            try shells(config, directory: integration.path)
            try launch(config)
        }
    }

    private static func shells(_ config: SessionCommandConfig, directory: String) throws {
        let commands: [(String, SessionShell?)] = [
            ("/bin/bash", nil), ("/usr/local/bin/bash", .bash), ("bash", .bash), ("nu", .nushell),
            ("elvish", .elvish), ("fish", .fish), ("/bin/zsh", .zsh), ("sh", nil),
        ]
        for (command, shell) in commands {
            try check(SessionShell.detect(Array(command.utf8)) == shell, command)
        }
        func setup(_ text: String, _ env: SessionEnvironment = SessionEnvironment(),
                   _ request: SessionCommandConfig? = nil) throws -> (Int32, String?) {
            let invocation = SessionArguments(values: [Array(text.utf8)], expression: true)
            let result = try env.integrate(request ?? config, arguments: invocation)
            return (result.shell, result.command.map { String(decoding: $0, as: UTF8.self) })
        }
        for option in ["-c", "-ic", "--posix"] {
            let result = try setup("bash \(option) ls")
            try check(result == (0, nil), "bash \(option)")
        }
        let bash = SessionEnvironment()
        bash.set("ENV", Array("/old".utf8))
        bash.set("HISTFILE", Array("/history".utf8))
        let result = try setup(#"bash --norc --noprofile --rcfile "/path with spaces" -l"#, bash)
        try check(result == (1, "bash --posix -l"), "bash rewrite")
        try check(bash.get("GHOSTTY_BASH_INJECT") == Array("1 --norc --noprofile".utf8), "bash flags")
        try check(bash.get("GHOSTTY_BASH_RCFILE") == Array("/path with spaces".utf8), "bash rcfile")
        try check(bash.get("GHOSTTY_BASH_ENV") == Array("/old".utf8), "old ENV")
        try check(bash.get("HISTFILE") == Array("/history".utf8), "preserve history")
        try check(bash.get("ENV") == Array("\(directory)/bash/ghostty.bash".utf8), "bash ENV")
        let fresh = SessionEnvironment()
        let positional = try setup("bash -- -c", fresh)
        try check(positional == (1, "bash --posix -- -c"), "positional bash arguments")
        try check(fresh.get("GHOSTTY_BASH_UNEXPORT_HISTFILE") == [49], "default history")
        for existing in ["", "/existing"] {
            let fish = SessionEnvironment()
            fish.set("XDG_DATA_DIRS", Array(existing.utf8))
            _ = try setup("fish", fish)
            let expected = existing.isEmpty ? directory : directory + ":" + existing
            try check(fish.get("XDG_DATA_DIRS") == Array(expected.utf8), "fish XDG")
        }
        let nu = try setup("nu -l")
        try check(nu == (4, "nu --execute 'use ghostty *' -l"), "nu rewrite")
        for flag in ["--command", "--lsp", "-c"] {
            let env = SessionEnvironment()
            let skipped = try setup("nu \(flag)", env)
            try check(skipped == (0, nil) && env.get("GHOSTTY_SHELL_INTEGRATION_XDG_DIR") != nil, "nu \(flag)")
        }
        var forced = config
        forced.shell = SessionShell.zsh.rawValue
        let zsh = SessionEnvironment()
        zsh.set("ZDOTDIR", Array("/user".utf8))
        let unchanged = try setup("custom", zsh, forced)
        try check(unchanged == (5, nil), "force zsh")
        try check(zsh.get("ZDOTDIR") == Array("\(directory)/zsh".utf8) && zsh.get("GHOSTTY_ZSH_ZDOTDIR") == Array("/user".utf8), "ZDOTDIR")
        var missing = config
        missing.resources = field("/dev/null")
        for name in ["bash", "zsh", "fish", "nu"] {
            let skipped = try setup(name, SessionEnvironment(), missing)
            try check(skipped == (0, nil), "missing integration for \(name)")
        }
    }

    private static func launch(_ source: SessionCommandConfig) throws {
        var request = source
        request.features = 63
        request.blink = true
        request.cwd = field("/tmp")
        request.binary = field("/test/bin")
        request.arguments = [field("/bin/sh"), field("-c"), field("echo hello"), field("")]
        request.overrides = [(field("TERM"), field("override")), (field("CUSTOM"), field("initial"))]
        request.surfaceEnvironment = ["CUSTOM": "surface", "PWD": "old", "CGHOSTTY_CLAUDE_COMPATIBILITY": "old"]
        for enabled in [true, false] {
            request.compatibility = enabled
            let environment = SessionEnvironment()
            let result = try environment.prepare(request)
            defer { free(UnsafeMutableRawPointer(mutating: result.argv)) }
            free(UnsafeMutableRawPointer(mutating: result.envp))
            try check(environment.get("TERM") == Array("override".utf8), "configuration override")
            try check(environment.get("PATH") == Array("/test/bin".utf8), "binary directory")
            try check(environment.get("CUSTOM") == Array("surface".utf8), "surface override")
            try check(environment.get("PWD") == Array("/tmp".utf8), "configured directory")
            try check(environment.get("CGHOSTTY_CLAUDE_COMPATIBILITY") == (enabled ? [49] : nil), "compatibility")
            try check(environment.get("GHOSTTY_SHELL_FEATURES") == Array("cursor:blink,path,ssh-env,ssh-terminfo,sudo,title".utf8), "shell features")
            try check(result.cwd.value == Array("/tmp".utf8), "directory lifetime")
            try check(result.display.value == Array("/bin/sh -c echo hello ".utf8), "display lifetime")
            guard let argv = result.argv else { throw ReplayError("missing argv") }
            try check(argv[4] == nil && argv[3]?.pointee == 0 && String(cString: argv[2]!) == "echo hello", "argument boundaries")
        }
    }
}
