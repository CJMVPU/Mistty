import Foundation
import GhosttyKit

nonisolated struct FontFaceCommand {
    private static let fields: Set<String> = ["cp", "string", "style", "presentation"]
    private static let styles = ["regular", "bold", "italic", "bold_italic"]
    private var codepoint: UInt32?
    private var text: String?
    private var invalidText = false
    private var style = CoreTextFontCollection.Style.regular
    private var presentation: CoreTextFontCollection.Presentation?
    private var errors = ""

    init(arguments: [String]) {
        for (index, argument) in arguments.enumerated().dropFirst() where argument.hasPrefix("--") {
            let parts = argument.dropFirst(2).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let key = parts.first, Self.fields.contains(String(key)) else { continue }
            func diagnostic(_ value: Substring?) -> String {
                let reason = value.map { "invalid value \"\($0)\"" } ?? "value required"
                let suffix = key == "style" ? ", valid values are: " + Self.styles.joined(separator: ", ") : ""
                return "config error: cli:\(index):\(key): \(reason)\(suffix)\n"
            }
            guard parts.count == 2 else { errors += diagnostic(nil); continue }
            let value = parts[1]
            switch key {
            case "cp":
                if value.isEmpty {
                    codepoint = nil
                } else if let cp = ConfigurationText.unsignedInteger(value.utf8, allowPrefix: true), cp <= 0x10FFFF {
                    codepoint = cp
                } else {
                    errors += diagnostic(value)
                }
            case "string":
                text = value.isEmpty ? nil : String(value)
                // Swift repairs malformed argv; the CLI must still report an invalid UTF-8 operand.
                invalidText = index < Int(CommandLine.argc) && CommandLine.unsafeArgv[index].map {
                    String(cString: $0) == argument && String(validatingCString: $0) == nil
                } == true
            case "style":
                if value.isEmpty {
                    style = .regular
                } else if let i = Self.styles.firstIndex(of: String(value)), let parsed = CoreTextFontCollection.Style(rawValue: UInt8(i)) {
                    style = parsed
                } else {
                    errors += diagnostic(value)
                }
            default:
                switch value {
                case "": presentation = nil
                case "text": presentation = .text
                case "emoji": presentation = .emoji
                default: errors += diagnostic(value)
                }
            }
        }
    }

    var validationMessage: String? {
        if !errors.isEmpty { return errors }
        if codepoint == nil && text == nil { return "You must specify a codepoint with --cp or a string with --string\n" }
        return nil
    }

    func run() throws -> Int32 {
        var request = ConfigurationRequest()
        request.input = .defaults
        request.cli = true
        request.finalize = true
        let storage: ConfigurationStorage
        do { storage = try ConfigurationStorage.compileStrict(&request) } catch let error as ConfigurationStorage.ParseFailure {
            try write("Unable to load config: error." + error.name)
            return 1
        }
        return try withExtendedLifetime(storage) {
            let meta = storage.metadata
            let diagnostics = UnsafeBufferPointer(start: meta.diagnostics, count: meta.count).compactMap { raw -> String? in
                let diagnostic = SettingsDiagnostic(core: raw)
                if raw.location < 2, let key = diagnostic.key, Self.fields.contains(key) { return nil }
                return "config error: " + diagnostic.rawMessage + "\n"
            }.joined()
            var scalars = codepoint.map { [$0] } ?? []
            if !invalidText, let text { scalars.append(contentsOf: text.unicodeScalars.map(\.value)) }
            var output = ""
            let lookupFailure = ConfiguredFontFaces.visit(storage.allocation, scalars: scalars, style: style, presentation: presentation) { cp, face in
                let hex = String(cp, radix: 16, uppercase: true)
                output += "U+" + (hex.count < 2 ? "0" : "") + hex + " « " + String(Unicode.Scalar(cp) ?? "\u{FFFD}") + " » "
                switch face {
                case .family(let family): output += "found in face “" + family + "”.\n"
                case .sprite: output += "is handled by Ghostty's internal sprites.\n"
                case .missing: output += "not found.\n"
                }
            }
            try write(output + diagnostics)
            if let lookupFailure {
                switch lookupFailure {
                case .configuration(let error): try write("Unable to initialize font config: error." + error)
                case .grid(let error): try write("Unable to get font grid: error." + error)
                case .face(let error): try write("Unable to get face: error." + error)
                }
                return 1
            }
            if invalidText {
                try write("Unable to parse string as unicode: error.InvalidUtf8")
                return 1
            }
            return 0
        }
    }

    private func write(_ text: String) throws {
        try FileHandle.standardOutput.write(contentsOf: Data(text.utf8))
    }
}
