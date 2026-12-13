import Darwin
import Foundation

/// Generated from the declarations used by the settings parser and key bindings.
nonisolated struct CommandReference: Decodable {
    struct Action: Decodable {
        let name: String
        let help: String?
    }

    let options: [String: String]
    let actions: [Action]

    static func load() throws -> Self {
        guard let url = Bundle.main.url(forResource: "command-reference", withExtension: "json", subdirectory: "mistty") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }

    func listActions(docs: Bool) -> String {
        var output = ""
        var pending = ""
        for action in actions {
            if !docs {
                output += action.name + "\n"
                continue
            }
            // Undocumented aliases share the previous action's documentation.
            if let help = action.help {
                output += pending + "\n"
                var lines = help.components(separatedBy: "\n")
                if lines.last == "" { lines.removeLast() }
                pending = lines.map { "  " + $0 + "\n" }.joined()
            }
            output += action.name + ":\n"
        }
        return output + pending
    }

    static func explain(_ arguments: [String]) throws -> Int32 {
        var option: String?
        var action: String?
        var positional: String?
        var usePager = true
        for arg in arguments {
            if arg.hasPrefix("--option=") {
                option = String(arg.dropFirst("--option=".count))
            } else if arg.hasPrefix("--keybind=") {
                action = String(arg.dropFirst("--keybind=".count))
            } else if arg == "--no-pager" {
                usePager = false
            } else if !arg.hasPrefix("-") {
                positional = arg
            }
        }
        guard let name = action ?? option ?? positional else {
            let usage = """
            Usage: mistty +explain-config <option>
                   mistty +explain-config --option=<option>
                   mistty +explain-config --keybind=<action>

            """
            try FileHandle.standardError.write(contentsOf: Data(usage.utf8))
            return 1
        }

        let catalog = try load()
        let help: String?
        if action != nil {
            help = catalog.actions.first { $0.name == name }?.help
        } else if option != nil {
            help = catalog.options[name]
        } else {
            help = catalog.options[name] ?? catalog.actions.first { $0.name == name }?.help
        }
        let output = (help ?? "Unknown: '\(name)'.") + "\n"
        try withOutput(usePager: usePager) { stream, _ in try stream.write(contentsOf: Data(output.utf8)) }
        return help == nil ? 1 : 0
    }

    static func withOutput(usePager: Bool, _ body: (FileHandle, Bool) throws -> Void) throws {
        let environment = ProcessInfo.processInfo.environment
        let pager = environment["GHOSTTY_PAGER"] ?? environment["PAGER"] ?? "less"
        guard usePager, !pager.isEmpty, isatty(STDOUT_FILENO) != 0 else {
            return try body(.standardOutput, false)
        }
        let path = environment["PATH"] ?? "/usr/bin:/bin"
        let candidates = pager.contains("/") ? [pager] : path.components(separatedBy: ":").map {
            URL(fileURLWithPath: $0.isEmpty ? "." : $0, isDirectory: true).appendingPathComponent(pager).path
        }
        guard let executable = candidates.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            return try body(.standardOutput, false)
        }

        let pipe = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.standardInput = pipe
        do {
            try process.run()
        } catch {
            return try body(.standardOutput, false)
        }
        defer {
            try? pipe.fileHandleForWriting.close()
            process.waitUntilExit()
        }
        try body(pipe.fileHandleForWriting, true)
    }
}
