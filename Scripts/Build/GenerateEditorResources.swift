// Render native shell and editor templates using the configuration and CLI
// option types in the app catalog. Templates carry the shell scripts verbatim.
import Foundation

struct ResourceSchema: Decodable {
    struct Option: Decodable {
        enum Kind: String, Decodable {
            case boolean, optionalBoolean, enumeration, optionalEnum, flags, path, optional, other
        }

        let name: String
        let kind: Kind
        let values: [String]

        var bashFlag: String {
            kind == .boolean || kind == .optionalBoolean ? "'--\(name) '" : "--\(name)="
        }

        // Config parsers and CLI-option parsers have different optional-enum semantics.
        var configValues: [String] {
            switch kind {
            case .enumeration: values
            case .flags: values.flatMap { [$0, "no-" + $0] }
            default: []
            }
        }

        var actionValues: [String] { kind == .enumeration || kind == .optionalEnum ? values : [] }

        enum ValueSource: String { case fonts, themes, dirs, files }

        var configSource: ValueSource? {
            if name.hasPrefix("font-family") { return .fonts }
            if name == "theme" { return .themes }
            if name == "working-directory" { return .dirs }
            return kind == .path ? .files : nil
        }
    }

    struct Field: Decodable {
        let option: Option
        let setting: Setting?
        let user: Bool
        let help: String?
    }

    struct Action: Decodable {
        let name: String
        let help: [String]
        let options: [Option]
        var bashName: String { name.replacingOccurrences(of: "-", with: "_") }
        var swiftName: String {
            let parts = name.split(separator: "-")
            return String(parts[0]) + parts.dropFirst().map { $0.capitalized }.joined()
        }
    }

    let config: [Field]
    let actions: [Action]
}

func bashValues(_ values: [String]) -> String {
    "_compreply compgen -W \"\(values.joined(separator: " "))\" -- \"$cur\"; _add_spaces ;;"
}

func bashConfig(_ option: ResourceSchema.Option) -> String {
    if let source = option.configSource { return "_\(source.rawValue) ;;" }
    return option.configValues.isEmpty ? "return ;;" : bashValues(option.configValues)
}

func bashAction(_ action: ResourceSchema.Action) -> String {
    var lines = ["      +\(action.name))", "        case $prev in"]
    for option in action.options {
        let completion: String
        if !option.actionValues.isEmpty {
            completion = bashValues(option.actionValues)
        } else if option.kind == .boolean {
            completion = "return ;;"
        } else if option.name == "config-file" {
            completion = [.optional, .optionalBoolean].contains(option.kind) ? "return ;;" : "_files ;;"
        } else {
            completion = "return;;"
        }
        lines.append("          --\(option.name)) \(completion)")
    }
    lines.append("          *) _compreply compgen -W \"$\(action.bashName)\" -- \"$cur\" ;;")
    lines += ["        esac", "      ;;"]
    return lines.joined(separator: "\n")
}

func zshValues(_ values: [String]) -> String {
    values.isEmpty ? "( )" : "(\(values.joined(separator: " ")))"
}

func zshConfig(_ option: ResourceSchema.Option) -> String {
    let value: String
    if let source = option.configSource {
        value = source == .dirs ? "{_files -/}" : "_\(source.rawValue)"
    } else if option.kind == .boolean {
        return ""
    } else {
        value = zshValues(option.configValues)
    }
    return "=-:::" + value
}

func zshAction(_ action: ResourceSchema.Action) -> String {
    var lines = ["        (+\(action.name))", "          _arguments \\"]
    for option in action.options {
        let value = option.name == "config-file" && option.actionValues.isEmpty ? "_files" : zshValues(option.actionValues)
        let suffix = option.kind == .boolean ? "" : "=-:::" + value
        lines.append("            '--\(option.name)\(suffix)' \\")
    }
    return (lines + ["        ;;"]).joined(separator: "\n")
}

func fishDescription(_ text: String) -> String {
    var description = ""
    var characters = text.makeIterator()
    var next = characters.next()
    while let character = next {
        next = characters.next()
        switch character {
        case ".":
            description.append(character)
            if next == nil || next == " " || next == "\n" { return description }
        case "\n":
            if !description.isEmpty && description.last != " " { description.append(" ") }
        case "\"": description += "\\\""
        default: description.append(character)
        }
    }
    return description
}

func fishValues(_ values: [String]) -> String {
    values.isEmpty ? "" : " -a \"\(values.joined(separator: " "))\""
}

func fishConfig(_ field: ResourceSchema.Field) -> String {
    let option = field.option
    var line = "complete -c mistty -n \"not __fish_seen_subcommand_from $commands\" -l " + option.name
    line += option.kind == .boolean ? " " : " -r"
    switch option.configSource {
    case .fonts: line += #" -f  -a "(mistty +list-fonts | grep '^[A-Z]')""#
    case .themes: line += #" -f -a "(mistty +list-themes | sed -E 's/^(.*) \(.*\$/\1/')""#
    case .dirs: line += #" -f -k -a "(__fish_complete_directories)""#
    case .files: line += " -F"
    case nil: line += " -f" + fishValues(option.configValues)
    }
    if let help = field.help { line += " -d \"\(fishDescription(help))\"" }
    return line
}

func fishAction(_ action: ResourceSchema.Action) -> [String] {
    action.options.map { option in
        let command = "complete -c mistty -n \"__fish_seen_subcommand_from +\(action.name)\" -l \(option.name)"
        let required = option.kind == .boolean ? "" : " -r"
        return command + required + (option.name == "config-file" ? " -F" : " -f") + fishValues(option.actionValues)
    }
}

extension ResourceSchema {
    var substitutions: [String: String] {
        let fields = config.filter(\.user)
        let names = config.map(\.option.name)
        let commands = actions.filter { !$0.options.isEmpty }
        return [
            "REGEX_KEYWORDS": names.joined(separator: "|"),
            "VIM_KEYWORDS": names.map { "\t\\ " + $0 }.joined(separator: "\n"),
            "ACTIONS": actions.map { "+" + $0.name }.joined(separator: " "),
            "FISH_CONFIG": fields.map(fishConfig).joined(separator: "\n"),
            "FISH_ACTION_OPTIONS": actions.filter { !["version", "help"].contains($0.name) }.flatMap(fishAction).joined(separator: "\n"),
            "ZSH_ACTIONS": actions.map { "        '+\($0.name)'" }.joined(separator: "\n"),
            "ZSH_CONFIG": fields.map { "    \"--\($0.option.name)\(zshConfig($0.option))\" \\" }.joined(separator: "\n"),
            "ZSH_ACTION_OPTIONS": commands.map(zshAction).joined(separator: "\n"),
            "BASH_ACTIONS": actions.map { "  topLevel+=\" +\($0.name)\"" }.joined(separator: "\n"),
            "BASH_CONFIG_OPTIONS": fields.map { "    config+=\" \($0.option.bashFlag)\"" }.joined(separator: "\n"),
            "BASH_CONFIG_VALUES": fields.map { "      --\($0.option.name)) \(bashConfig($0.option))" }.joined(separator: "\n"),
            "BASH_ACTION_OPTIONS": commands.map {
                "    local \($0.bashName)=\"\($0.options.map(\.bashFlag).joined(separator: " ")) --help\""
            }.joined(separator: "\n"),
            "BASH_ACTION_VALUES": commands.map(bashAction).joined(separator: "\n")
        ]
    }
}

enum GeneratorError: Error { case arguments, invalidTemplate(String) }

struct Binding: Codable {
    let name: String
    let help: String?
}

struct Reference: Encodable {
    let options: [String: String]
    let actions: [Binding]
}

struct Setting: Codable {
    var key: String?
    let group: Int
    let title: String
    let guideTitle: String
    let editable: Bool
    let note: String
    let kind: String
    var choices: [String]?
    var flags: [String]?
    let multiline: Bool
    let defaults: String
    let example: String
    var order: Int?
}

extension ResourceSchema {
    func generateCatalog(in directory: URL, version: String, docs: Bool) throws {
        let bindings = try JSONDecoder().decode([Binding].self, from: Data(contentsOf: URL(fileURLWithPath: "Resources/Input/actions.json")))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var settings: [Setting] = []
        var options: [String: String] = [:]
        for field in config {
            let option = field.option
            options[option.name] = field.help
            guard var setting = field.setting else { continue }
            setting.key = option.name
            if setting.choices == nil {
                setting.choices = setting.kind == "bool" ? ["true", "false"] : (option.kind == .enumeration ? option.values : [])
            }
            setting.flags = setting.flags ?? (option.kind == .flags ? option.values : [])
            settings.append(setting)
        }
        settings.sort { ($0.order ?? -1) < ($1.order ?? -1) }
        for index in settings.indices {
            guard settings[index].order == index else { throw GeneratorError.invalidTemplate("settings order") }
            settings[index].order = nil
        }
        try encoder.encode(settings).write(to: directory.appendingPathComponent("settings-catalog.json"))
        let reference = Reference(options: options, actions: bindings)
        try encoder.encode(reference).write(to: directory.appendingPathComponent("command-reference.json"))
        guard docs else { return }
        func entry(_ name: String, _ lines: [String]?) -> String {
            var result = "**`\(name)`**\n\n"
            guard let lines else { return result }
            for (index, line) in lines.enumerated() {
                result += (index == 0 ? ":   " : "    ") + line + "\n"
            }
            return result + "\n\n"
        }
        for section in [1, 5] {
            func template(_ name: String) throws -> String {
                let path = "Scripts/Build/mdgen/ghostty_\(section)_\(name).md"
                return try String(contentsOfFile: path, encoding: .utf8).replacingOccurrences(of: "@@VERSION@@", with: version)
            }
            var text = try template("header")
            if section == 1 {
                text += "\n# COMMAND LINE ACTIONS\n\n"
                for command in actions {
                    let prefix = ["help", "version"].contains(command.name) ? "--" : "+"
                    text += entry(prefix + command.name, command.help)
                }
            }
            text += "\n# CONFIGURATION OPTIONS\n\n"
            for field in config where field.user {
                text += entry((section == 1 ? "--" : "") + field.option.name, field.help?.components(separatedBy: "\n"))
            }
            if section == 5 {
                text += "\n# KEYBIND ACTIONS\n\n"
                for binding in bindings {
                    text += entry(binding.name, binding.help?.components(separatedBy: "\n"))
                }
            }
            text += try template("footer")
            try text.write(to: directory.appendingPathComponent("doc/mistty.\(section).md"), atomically: true, encoding: .utf8)
        }
    }
}

@main struct GenerateEditorResources {
    static func main() throws {
        var arguments = CommandLine.arguments.dropFirst().makeIterator()
        guard let schemaPath = arguments.next(), let commandsPath = arguments.next(),
              let version = arguments.next(), let compiler = arguments.next(), let mode = arguments.next(),
              let catalog = arguments.next(), let terminfoPath = arguments.next(),
              let swiftPath = arguments.next() else { throw GeneratorError.arguments }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let fields = try decoder.decode([ResourceSchema.Field].self, from: Data(contentsOf: URL(fileURLWithPath: schemaPath)))
        let commands = try decoder.decode([ResourceSchema.Action].self, from: Data(contentsOf: URL(fileURLWithPath: commandsPath)))
        let schema = ResourceSchema(config: fields, actions: commands)
        let terminfo = try String(contentsOfFile: terminfoPath, encoding: .utf8)
        let terminfoVersion = Data(terminfo.utf8).withUnsafeBytes(wyhash)
        try schema.generateCatalog(in: URL(fileURLWithPath: catalog), version: version,
                                   docs: FileManager.default.fileExists(atPath: catalog + "/doc"))
        var swift = """
        // Generated from the command catalog, the effective build settings and the terminfo source.
        nonisolated enum NativeCommand: String, CaseIterable {

        """
        for command in commands {
            swift += "    case \(command.swiftName) = \(String(reflecting: command.name))\n"
        }
        swift += "\n    var help: String {\n        switch self {\n"
        for command in commands {
            let help = command.help.joined(separator: "\n") + "\n"
            swift += "        case .\(command.swiftName): \(String(reflecting: help))\n"
        }
        swift += "        }\n    }\n}\n\n"
        swift += """
        nonisolated enum NativeBuild {
            static let version = \(String(reflecting: version))
            static let compiler = \(String(reflecting: compiler))
            static let mode = \(String(reflecting: mode))
            static let terminfoVersion = \(String(reflecting: terminfoVersion))
            static let terminfo = \(String(reflecting: terminfo))
        }

        """
        try swift.write(toFile: swiftPath, atomically: true, encoding: .utf8)
        let substitutions = schema.substitutions
        while let input = arguments.next() {
            guard let output = arguments.next() else { throw GeneratorError.arguments }
            let template = try String(contentsOfFile: input, encoding: .utf8)
            let parts = template.components(separatedBy: "@@")
            guard !parts.count.isMultiple(of: 2) else { throw GeneratorError.invalidTemplate(input) }
            let contents = try parts.enumerated().map { index, text in
                if index.isMultiple(of: 2) { return text }
                guard let value = substitutions[text] else { throw GeneratorError.invalidTemplate("\(input): \(text)") }
                return value
            }.joined()
            try contents.write(toFile: output, atomically: true, encoding: .utf8)
        }
    }
}
