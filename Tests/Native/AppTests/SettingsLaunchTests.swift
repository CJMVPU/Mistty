import Foundation
import Testing
@testable import Mistty

@MainActor struct SettingsLaunchTests {
    @Test func upgradePreservesCurrentAndPreviousSettings() throws {
        let input = SettingsStore.Input(values: [
            "claude-compatibility": "true", "window-theme": "ghostty", "term": "xterm-ghostty",
            "theme": "Ghostty Default Style Dark", "font-family": "Menlo", "command": "echo ghostty",
        ])
        let record = SettingsStore.Record(current: input, previous: input)
        let bytes = try JSONEncoder().encode(record)
        let restored = try JSONDecoder().decode(SettingsStore.Record.self, from: bytes)
        for settings in [restored.current, try #require(restored.previous)] {
            #expect(settings.values == [
                "window-theme": "mistty", "term": "xterm-mistty", "theme": "Mistty Default Dark",
                "font-family": "Menlo", "command": "echo ghostty",
            ])
        }
        #expect(restored.revision == record.revision)
    }

    @Test func desktopAndCLILaunchesResolveShellAndHomeIndependently() {
        typealias Launch = ConfigurationLaunch
        let shell = Array("/env/shell".utf8)
        let account = (Array("/account/shell".utf8), Array("/account/home".utf8))
        var lookups = 0
        func resolve(_ directory: Launch.Directory = .automatic, _ flags: Launch.Origin = [], environment: [UInt8]? = nil) -> Launch.Defaults {
            Launch.resolve(directory, path: nil, origin: flags.union(.lookup), shell: { environment }, account: {
                lookups += 1
                return account
            })
        }
        let desktop = resolve(.automatic, [.desktop, .arguments, .terminal], environment: shell)
        #expect(desktop.directory == .path && desktop.path == account.1 && desktop.shell == account.0)
        #expect(lookups == 1)
        for flag: Launch.Origin in [.arguments, .terminal] {
            let inherited = resolve(.automatic, flag, environment: shell)
            #expect(inherited.directory == .inherit && inherited.shell == shell)
        }
        let explicit = resolve(.inherit, [.hasCommand, .desktop])
        #expect(explicit.directory == .inherit && explicit.shell == nil)
        #expect(lookups == 1)
        let home = resolve(.home, .arguments, environment: [])
        #expect(home.path == account.1 && home.shell == [])
        let fallback = resolve(.inherit, .arguments)
        #expect(fallback.shell == account.0 && fallback.path == nil)
        #expect(lookups == 3)
        let missing = Launch.resolve(.home, path: nil, origin: .lookup, shell: { nil }, account: { (nil, nil) })
        #expect(missing.directory == .inherit && missing.shell == nil)
    }

    @Test func desktopDefaultUsesTheCurrentAccountEvenWhenHOMEOrSHELLAreOverridden() throws {
        let account = SessionLogin.withCurrentRecord { (ConfigurationLaunch.bytes($0?.pw_shell), ConfigurationLaunch.bytes($0?.pw_dir)) }
        let shell = try #require(account.0)
        let home = try #require(account.1)
        #expect(!shell.isEmpty && !home.isEmpty)
        let result = ConfigurationLaunch.resolve(.automatic, path: nil, origin: [.desktop, .lookup],
            shell: { Array("/env/shell".utf8) }, account: { (shell, home) })
        #expect(result.shell == shell && result.path == home)
        let fixture = Array("~/child".utf8)
        #expect(try ConfigurationLaunch.expand(fixture, home: { [] }, limit: 6) == Array("/child".utf8))
        #expect(throws: ConfigurationLaunch.ExpansionError.homeTooLong) {
            try ConfigurationLaunch.expand(fixture, home: { Array("/too/long".utf8) }, limit: 5)
        }
        #expect(throws: ConfigurationLaunch.ExpansionError.pathTooLong) {
            try ConfigurationLaunch.expand(fixture, home: { [] }, limit: 5)
        }
    }

    @Test func embeddedSessionsFilterLaunchVariablesBeforeApplyingConfiguration() throws {
        let strings = ["LANGUAGE=fr", "MISTTY_MAC_LAUNCH_SOURCE=app", "__XCODE_BUILT_PRODUCTS_DIR_PATHS=",
                       "DYLD_LIBRARY_PATH=/injected", "MISTTY_LOG=debug", "MISTTY_SURFACE_ID=stale", "USER_VALUE=one=two"]
        let copies = strings.map { strdup($0)! }
        defer { for copy in copies { free(copy) } }
        let pointers: [UnsafePointer<CChar>?] = copies.map { UnsafePointer($0) } + [nil]
        pointers.withUnsafeBufferPointer { block in
            let environment = SessionEnvironment()
            environment.inherit(block.baseAddress, surfaceID: 0x123, launchd: false)
            #expect(environment.get("LANGUAGE") == nil)
            #expect(environment.get("MISTTY_MAC_LAUNCH_SOURCE") == nil)
            #expect(environment.get("DYLD_LIBRARY_PATH") == nil)
            #expect(environment.get("MISTTY_LOG") == nil)
            #expect(environment.get("MISTTY_SURFACE_ID") == Array("0x0000000000000123".utf8))
            #expect(environment.get("USER_VALUE") == Array("one=two".utf8))
            let cli = SessionEnvironment()
            cli.inherit(block.baseAddress! + 3, surfaceID: 1, launchd: false)
            #expect(cli.get("DYLD_LIBRARY_PATH") == Array("/injected".utf8))
        }
    }

    @Test func sessionOverridesPreserveFirstCommandAndCopyLiteralInput() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("session-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = #"""
        IFS= read -r input
        printf '%s\n%s\n%s\n%s\n' "$1" "$LOCAL" "$FALLBACK" "$input" > "$REPORT.tmp"
        mv "$REPORT.tmp" "$REPORT"
        exec /bin/cat
        """#
        try script.write(to: root.appendingPathComponent("probe.sh"), atomically: true, encoding: .utf8)
        let config = try TemporaryConfig("""
        working-directory = "\(root.path)"
        shell-integration = none
        initial-command = direct:/bin/sh ./probe.sh first
        command = direct:/bin/sh ./probe.sh configured
        env = LOCAL=config
        env = FALLBACK=kept
        input = raw:config\\n
        """)
        let app = TerminalRuntime.App(configPath: config.temporaryFile.path)
        for (index, expectedCommand) in ["first", "override", "configured"].enumerated() {
            let report = root.appendingPathComponent("result-\(index)")
            var configuration = TerminalRuntime.SurfaceConfiguration()
            configuration.workingDirectory = root.appendingPathComponent("missing").path
            if index != 2 { configuration.command = "/bin/sh ./probe.sh override" }
            configuration.environmentVariables = ["REPORT": report.path]
            if index != 2 { configuration.environmentVariables["LOCAL"] = "new" }
            let literal = #"字\n\"raw"#
            if index != 2 { configuration.initialInput = literal + "\n" }
            let view = TerminalRuntime.SurfaceView(app, baseConfig: configuration)
            let surface = try #require(view.surfaceModel)
            try await NativeTestWait.until("child wrote session launch values", timeout: .seconds(5), polling: .milliseconds(10),
                diagnostics: { NativeTestWait.surfaceState(surface, view: view) }, {
                FileManager.default.fileExists(atPath: report.path)
            })
            let output = try String(contentsOf: report, encoding: .utf8)
            let expected = [expectedCommand, index == 2 ? "config" : "new", "kept", index == 2 ? "config" : literal, ""]
            #expect(output == expected.joined(separator: "\n"))
            withExtendedLifetime(view) {}
        }
    }

    @Test(arguments: [false, true])
    func startupInputPreservesBinaryOrderAndExplicitEmptyOverride(emptyOverride: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("middle")
        if !emptyOverride { try Data([0x4D, 0x80]).write(to: path) }
        let config = try TemporaryConfig("""
        shell-integration = none
        input = raw:A\\x00
        input = path:\(path.path)
        input = raw:Z\\n
        """)
        let app = TerminalRuntime.App(configPath: config.temporaryFile.path)
        let output = root.appendingPathComponent("result")
        var configuration = TerminalRuntime.SurfaceConfiguration()
        configuration.workingDirectory = root.path
        if emptyOverride { configuration.initialInput = "" }
        configuration.command = emptyOverride ? ": > result" : "/bin/sh -c '/bin/dd bs=1 count=6 of=partial && /bin/mv partial result'"
        let view = TerminalRuntime.SurfaceView(app, baseConfig: configuration)
        let surface = try #require(view.surfaceModel)
        try await NativeTestWait.until("child consumed startup input", timeout: .seconds(5), polling: .milliseconds(10),
            diagnostics: { NativeTestWait.surfaceState(surface, view: view) }, { FileManager.default.fileExists(atPath: output.path) })
        #expect(try Data(contentsOf: output) == (emptyOverride ? Data() : Data([0x41, 0, 0x4D, 0x80, 0x5A, 0x0A])))
        withExtendedLifetime(view) {}
    }

    @Test func migratedLaunchCommandsStartWithConfiguredDirectoryAndArguments() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("launch \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = root.appendingPathComponent("check.sh")
        try #"printf 'ready=%s:%s\n' "$1" "$2"; exec /bin/cat"#.write(to: script, atomically: true, encoding: .utf8)
        let source = root.appendingPathComponent("config.mistty")
        try """
        working-directory = "\(root.path)"
        shell-integration = none
        initial-command = direct:/bin/sh ./check.sh first $SHELL
        command = shell:/bin/sh ./check.sh next "$((6*7))"
        """.write(to: source, atomically: true, encoding: .utf8)
        let app = TerminalRuntime.App(configPath: source.path)
        #expect(app.config.errors.isEmpty)
        let store = SettingsStore(legacySource: source, directory: root.appendingPathComponent(".settings-state-" + source.lastPathComponent))
        #expect(FileManager.default.fileExists(atPath: store.url.path))
        for marker in ["ready=first:$SHELL", "ready=next:42"] {
            let view = TerminalRuntime.SurfaceView(app, baseConfig: .init())
            let surface = try #require(view.surfaceModel)
            try await NativeTestWait.until("configured shell and working directory", timeout: .seconds(5), polling: .milliseconds(10),
                diagnostics: { NativeTestWait.surfaceState(surface, expectedText: marker) }, {
                surface.readContents(viewport: false).contains(marker)
            })
            withExtendedLifetime(view) {}
        }
        let reopened = try #require(store.load(cli: false))
        #expect(reopened.errors.isEmpty)
        #expect(reopened.formattedEntry("working-directory") == "working-directory = \(root.path)\n")
    }
}
