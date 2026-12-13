import Darwin
import Foundation

extension TerminalRuntime {
    /// Select the app or one registered CLI command before starting AppKit.
    nonisolated enum Launch: Equatable {
        case application
        case command(Int)
        case invalid

        static func select(_ arguments: [String], commands: [String]) -> Self {
            var command: Int?
            var help = false
            for argument in arguments {
                switch argument {
                case "--version":
                    return commands.firstIndex(of: "version").map(Self.command) ?? .invalid
                case "--help", "-h": help = true
                case "-e" where command == nil: return .application
                default:
                    if argument.first == "+" {
                        guard command == nil, let index = commands.firstIndex(of: String(argument.dropFirst())) else { return .invalid }
                        command = index
                    }
                }
            }
            if let command { return .command(command) }
            if help { return commands.firstIndex(of: "help").map(Self.command) ?? .invalid }
            return .application
        }
    }
}

extension TerminalRuntime.Launch {
    nonisolated static func commandStatus(_ command: NativeCommand, arguments: [String]) -> Int32 {
        let flags = arguments.dropFirst().filter { !$0.hasPrefix("+") }
        do {
            switch command {
            case .version:
                let version = NativeBuild.version
                let parts = version.split(separator: "+", maxSplits: 1)
                let channel = parts[0].contains("-") ? "tip" : "stable"
                var output = ""
                let tty = isatty(STDOUT_FILENO) != 0
                if tty, parts.count == 2 {
                    output += "\u{1b}]8;;https://github.com/CJMVPU/Mistty/commit/\(parts[1])\u{1b}\\"
                }
                output += "Mistty \(version)\n\n"
                if tty { output += "\u{1b}]8;;\u{1b}\\" }
                output += """
                Version
                  - version: \(version)
                  - channel: \(channel)
                Build Config
                  - Swift version : \(NativeBuild.compiler)
                  - build mode    : .\(NativeBuild.mode)
                  - app runtime   : macOS
                  - font engine   : CoreText
                  - renderer      : MisttyGPU
                  - render worker : Swift (pthread)

                """
                try FileHandle.standardOutput.write(contentsOf: Data(output.utf8))
            case .help:
                guard flags.allSatisfy({ booleanValue($0, name: "help") != nil }) else { return 1 }
                let names = NativeCommand.allCases.map { "  +" + $0.rawValue + "\n" }.joined()
                try FileHandle.standardOutput.write(contentsOf: Data((usage + names + moreHelp).utf8))
            case .showConfig:
                var options = ConfigurationListing()
                for flag in flags {
                    if flag == "-h" || flag == "--help" { return try writeHelp(command) }
                    if let value = booleanValue(flag, name: "default") {
                        options.defaults = value
                    } else if let value = booleanValue(flag, name: "changes-only") {
                        options.changesOnly = value
                    } else if let value = booleanValue(flag, name: "docs") {
                        options.docs = value
                    } else if let value = booleanValue(flag, name: "template") {
                        options.template = value
                    } else if let value = booleanValue(flag, name: "no-pager") {
                        options.usePager = !value
                    } else {
                        return 1
                    }
                }
                if options.template {
                    let guide = try ConfigurationGuide.render(version: NativeBuild.version)
                    try CommandReference.withOutput(usePager: options.usePager) { file, _ in try file.write(contentsOf: Data(guide.utf8)) }
                } else {
                    try options.write()
                }
            case .listKeybinds:
                var defaults = false
                var docs = false
                for flag in flags {
                    if flag == "-h" || flag == "--help" { return try writeHelp(command) }
                    if let value = booleanValue(flag, name: "default") {
                        defaults = value
                    } else if let value = booleanValue(flag, name: "docs") {
                        docs = value
                    } else if booleanValue(flag, name: "plain") == nil {
                        return 1
                    }
                }
                let storage = try ConfigurationListing.load(defaults: defaults)
                return try withExtendedLifetime(storage) {
                    try SettingsValues(storage.value, storage.metadata).writeBindingListing(docs: docs) {
                        try FileHandle.standardOutput.write(contentsOf: $0)
                    }
                    return 0
                }
            case .listFonts:
                var family, style: String?
                var bold = false
                var italic = false
                for flag in flags {
                    if flag == "-h" || flag == "--help" { return try writeHelp(command) }
                    if flag.hasPrefix("--family=") {
                        family = flag == "--family=" ? nil : String(flag.dropFirst("--family=".count))
                    } else if flag.hasPrefix("--style=") {
                        style = flag == "--style=" ? nil : String(flag.dropFirst("--style=".count))
                    } else if let value = booleanValue(flag, name: "bold") {
                        bold = value
                    } else if let value = booleanValue(flag, name: "italic") {
                        italic = value
                    } else {
                        return 1
                    }
                }
                let listing = CoreTextFontRegistry.listing(family: family, style: style, bold: bold, italic: italic)
                try FileHandle.standardOutput.write(contentsOf: Data(listing.utf8))
            case .showFace:
                if flags.contains("-h") || flags.contains("--help") { return try writeHelp(command) }
                let query = FontFaceCommand(arguments: arguments)
                if let error = query.validationMessage {
                    try FileHandle.standardOutput.write(contentsOf: Data(error.utf8))
                    return 1
                }
                return try query.run()
            case .listColors:
                for flag in flags {
                    if flag == "-h" || flag == "--help" { return try writeHelp(command) }
                    guard booleanValue(flag, name: "plain") != nil else { return 1 }
                }
                let listing = TerminalNamedColors.listing.withUTF8Buffer { Data($0) }
                try FileHandle.standardOutput.write(contentsOf: listing)
            case .listThemes:
                var listing = ThemeListing()
                for flag in flags {
                    if flag == "-h" || flag == "--help" { return try writeHelp(command) }
                    if let path = booleanValue(flag, name: "path") {
                        listing.paths = path
                    } else if booleanValue(flag, name: "plain") != nil {
                        continue
                    } else if flag == "--color=" {
                        listing.filter = .all
                    } else if flag.hasPrefix("--color="), let color = ThemeListing.Filter(rawValue: String(flag.dropFirst(8))) {
                        listing.filter = color
                    } else {
                        return 1
                    }
                }
                return try listing.run()
            case .editConfig:
                if let flag = flags.first {
                    return flag == "-h" || flag == "--help" ? try writeHelp(command) : 1
                }
                let message = """
                请在 Mistty 中选择 Settings…（⌘,）打开设置窗口。设置由应用内部保存，保存后重启生效。
                Open Settings (Cmd+,) in Mistty. Settings are stored internally; restart after saving.

                """
                try FileHandle.standardOutput.write(contentsOf: Data(message.utf8))
            case .listActions:
                var docs = false
                for flag in flags {
                    if flag == "-h" || flag == "--help" { return try writeHelp(command) }
                    guard let value = booleanValue(flag, name: "docs") else { return 1 }
                    docs = value
                }
                let listing = try CommandReference.load().listActions(docs: docs)
                try FileHandle.standardOutput.write(contentsOf: Data(listing.utf8))
            case .ssh:
                let source = Data(NativeBuild.terminfo.utf8)
                return try SSHCommand(SSHCommand.processArguments).run(source: source, version: NativeBuild.terminfoVersion) {
                    try writeHelp(command)
                }
            case .sshCache:
                return try SSHCacheCommand.run(flags, version: NativeBuild.terminfoVersion) { try writeHelp(command) }
            case .validateConfig:
                var path: String?
                for flag in flags {
                    if flag == "-h" || flag == "--help" { return try writeHelp(command) }
                    let prefix = "--config-file="
                    guard flag.hasPrefix(prefix) else { return 1 }
                    path = flag.count == prefix.count ? nil : String(flag.dropFirst(prefix.count))
                }
                return try validateConfiguration(path: path)
            case .explainConfig:
                if flags.contains("-h") || flags.contains("--help") { return try writeHelp(command) }
                return try CommandReference.explain(flags)
            }
            return 0
        } catch let error as ConfigurationStorage.ParseFailure {
            TerminalRuntime.logger.error("CLI command failed error=error.\(error.name, privacy: .public)")
            return 1
        } catch {
            return 1
        }
    }

    private nonisolated static func validateConfiguration(path: String?) throws -> Int32 {
        let resolved = path.flatMap { realpath($0, nil) }
        defer { free(resolved) }
        if path != nil && resolved == nil { return 1 }
        var request = ConfigurationRequest()
        request.path = resolved.map { UnsafePointer($0) }
        request.input = resolved == nil ? .defaults : .file
        request.cli = resolved == nil
        request.finalize = true
        let storage = try ConfigurationStorage.compileStrict(&request)
        return try withExtendedLifetime(storage) {
            let meta = storage.metadata
            let diagnostics = UnsafeBufferPointer(start: meta.diagnostics, count: meta.count)
            guard !diagnostics.isEmpty else { return 0 }
            var output = Data()
            for diagnostic in diagnostics {
                if let source = diagnostic.source {
                    output.append(contentsOf: UnsafeRawBufferPointer(start: source, count: diagnostic.source_len))
                    output.append(contentsOf: ":\(diagnostic.line):".utf8)
                }
                if diagnostic.key_len > 0 {
                    output.append(contentsOf: UnsafeRawBufferPointer(start: diagnostic.key, count: diagnostic.key_len))
                    output.append(contentsOf: ": ".utf8)
                } else if diagnostic.location != 0 {
                    output.append(32)
                }
                output.append(contentsOf: UnsafeRawBufferPointer(start: diagnostic.detail, count: diagnostic.detail_len))
                output.append(10)
            }
            try FileHandle.standardOutput.write(contentsOf: output)
            return 1
        }
    }

    private nonisolated static func writeHelp(_ command: NativeCommand) throws -> Int32 {
        try FileHandle.standardOutput.write(contentsOf: Data(command.help.utf8))
        return 0
    }

    private nonisolated static func booleanValue(_ argument: String, name: String) -> Bool? {
        if argument == "--" + name { return true }
        let prefix = "--" + name + "="
        guard argument.hasPrefix(prefix) else { return nil }
        switch argument.dropFirst(prefix.count) {
        case "1", "t", "T", "true": return true
        case "", "0", "f", "F", "false": return false
        default: return nil
        }
    }

    private nonisolated static let usage = """
    Usage: mistty [+action] [options]

    Run the Mistty terminal emulator or a specific helper action.

    If no `+action` is specified, run the Mistty terminal emulator.
    All configuration keys are available as command line options.
    To specify a configuration key, use the `--<key>=<value>` syntax
    where key and value are the same format you'd put into a configuration
    file. For example, `--font-size=12` or `--font-family="Fira Code"`.

    To see all configuration options with their defaults and documentation,
    run `mistty +show-config --default --docs`.

    A special command line argument `-e <command>` can be used to run
    the specific command inside the terminal emulator. For example,
    `mistty -e top` will run the `top` command inside the terminal.

    On macOS, launching the terminal emulator from the CLI is not
    supported and only actions are supported. Use `open -na Mistty.app`
    instead, or `open -na Mistty.app --args --foo=bar --baz=quz` to pass
    arguments.

    Available actions:

    """

    private nonisolated static let moreHelp = """

    Specify `+<action> --help` to see the help for a specific action,
    where `<action>` is one of actions listed above.

    """
}
