import Foundation
import Testing
@testable import Mistty

@Suite
struct CommandReferenceTests {
    @Test func referenceCommandsUsePackagedDocumentation() throws {
        let commands = NativeCommand.allCases
        #expect(commands.count == 14)
        #expect(commands.allSatisfy { !$0.help.isEmpty })
        let reference = try CommandReference.load()
        #expect(reference.options["font-size"]?.isEmpty == false)
        #expect(reference.options["palette"] == nil)
        #expect(reference.actions.contains { $0.name == "copy_to_clipboard" && $0.help?.isEmpty == false })
    }

    @Test func bilingualTemplateKeepsFileIncludesOutOfTheEditorAndUsesPackagedDefaults() throws {
        let guide = try ConfigurationGuide.render(version: "test")
        #expect(guide.hasPrefix("# Mistty configuration guide v1\n# Mistty test"))
        let wordCharacters = try #require(guide.components(separatedBy: "# [selection-word-chars]").last?.components(separatedBy: "\n").dropFirst().first)
        #expect(wordCharacters.hasPrefix("# Default: \t"))
        #expect(wordCharacters.contains("\u{3000} / Example: selection-word-chars"))
        let fields = try SettingsField.loadGuide()
        for field in fields { #expect(guide.contains("\n# [\(field.key)] ")) }
        let include = try #require(fields.first { $0.key == "config-file" })
        #expect(include.editable == false)
        let active = guide.split(separator: "\n").filter { !$0.hasPrefix("#") }
        #expect(active == ["render-trace = false"])
        let bindings = try #require(fields.first { $0.key == "keybind" })
        for line in bindings.defaults.split(separator: "\n") { #expect(guide.contains("# " + line + "\n")) }
    }

    @MainActor @Test func configurationListingRetainsSourceOrderAndAuthoredChanges() throws {
        let source = "window-width = 93\nbackground-blur = 12\nbackground-blur = glass\ntitle = New window\n"
        let handle = try #require(TerminalRuntime.ConfigHandle.load(data: Data(source.utf8), source: URL(fileURLWithPath: "/tmp/show-config")))
        let baseline = try ConfigurationListing.load(defaults: true)
        let fields = SettingsValues(handle.value, handle.storage.metadata)
        var bytes = Data()
        let output = ConfigurationOutput(capacity: 4096) { bytes.append($0) }
        try fields.writeConfiguration(comparedTo: SettingsValues(baseline.value, baseline.metadata),
                                      docs: ["background-blur": "First\n\nSecond"], into: output)
        try output.flush()
        let text = try #require(String(data: bytes, encoding: .utf8))
        #expect(text.contains("# First\n# \n# Second\nbackground-blur = 12\n\n"))
        #expect(text.contains("window-width = 93\n"))
        #expect(!text.contains("keybind ="))
    }

    @MainActor @Test func bindingListingPreservesRootGroupsChainsAndNamedTables() throws {
        let source = """
        keybind = clear
        keybind = ctrl+h>j=new_window
        keybind = ctrl+h>k=close_window
        keybind = f1=undo
        keybind = chain=redo
        keybind = modal/f2=text:α=β
        """
        let handle = try #require(TerminalRuntime.ConfigHandle.load(data: Data(source.utf8), source: URL(fileURLWithPath: "/tmp/keybind-listing")))
        let values = SettingsValues(handle.value, handle.storage.metadata)
        let expected = "\nkeybind = ctrl+h>j=new_window\nkeybind = ctrl+h>k=close_window\n"
            + "\nkeybind = f1=undo\nkeybind = chain=redo\nkeybind = modal/f2=text:α=β\n"
        #expect(values.bindingListing(docs: true) == Data(expected.utf8))
        #expect(values.formatted("keybind") == expected.split(separator: "\n").joined(separator: "\n") + "\n")
    }

    @Test func invalidCodepointStopsBeforeCoreTextAndReportsArgumentPosition() {
        let query = FontFaceCommand(arguments: ["mistty", "+show-face", "--style=bold", "--cp=0x110000"])
        #expect(query.validationMessage == "config error: cli:3:cp: invalid value \"0x110000\"\n")
    }

    @Test func listsUndocumentedAliasesWithThePreviousDescription() {
        let reference = CommandReference(options: [:], actions: [
            .init(name: "first", help: "One\n\nTwo\n"),
            .init(name: "alias", help: nil),
            .init(name: "last", help: "End")
        ])
        #expect(reference.listActions(docs: false) == "first\nalias\nlast\n")
        #expect(reference.listActions(docs: true) == "\nfirst:\nalias:\n  One\n  \n  Two\n\nlast:\n  End\n")
    }
}

extension CommandReferenceTests {
    @Test func processArgumentsKeepRawChildBytesAndDiagnosticPositions() throws {
        var config = try ConfigurationStorage.openGeneration(dark: false)
        defer { ConfigurationStorage.disposeGeneration(config) }
        let arguments: [[UInt8]] = ["mistty", "+ignored", "--font-size=19", "wrong", "-e", "", "+child", "--"].map { Array($0.utf8) } + [[0xff]]
        try apply(arguments: arguments, to: &config)
        let buffers = ConfigurationSessionBuffers()
        defer { withExtendedLifetime(buffers) {} }
        let projection = try ConfigurationStorage.project(config, buffers: buffers)
        #expect(projection.session.layout.points == 19)
        let diagnostics = try #require(projection.metadata.diagnostics)
        #expect(projection.metadata.count == 1 && diagnostics.pointee.line == 3)
        let command = projection.session.initial_command
        let words = UnsafeBufferPointer(start: command.arguments, count: command.count).map {
            Array(UnsafeBufferPointer(start: $0.bytes, count: $0.count))
        }
        #expect(words == Array(arguments.dropFirst(5)))
    }

    @Test(arguments: [true, false])
    func argumentOverridesHaveTheirOwnFontAndReplayScope(keepDefaults: Bool) throws {
        var config = try ConfigurationStorage.openGeneration(dark: false)
        defer { ConfigurationStorage.disposeGeneration(config) }
        let source = Array("font-family = Old Family\nfont-size = 29\n".utf8)
        let path = Array("/tmp/mistty-option-test".utf8)
        try path.withUnsafeBufferPointer { path in
            try source.withUnsafeBufferPointer { source in
                try ConfigurationStorage.loadText(source, path: path, into: config)
            }
        }
        var args = ["mistty", "--font-family=First CLI", "--font-family=Second CLI"]
        if !keepDefaults { args.append("--config-default-files=false") }
        try apply(arguments: args.map { Array($0.utf8) }, to: &config)
        let buffers = ConfigurationSessionBuffers()
        defer { withExtendedLifetime(buffers) {} }
        let projection = try ConfigurationStorage.project(config, buffers: buffers)
        #expect((projection.session.layout.points == 29) == keepDefaults)
        let families = try #require(SettingsValues(config, projection.metadata).formatted("font-family"))
        #expect(families.contains("First CLI") && families.contains("Second CLI"))
        #expect(!families.contains("Old Family"))
    }

    private func apply(arguments: [[UInt8]], to config: inout UnsafeMutableRawPointer) throws {
        let storage = arguments.map { bytes in
            (bytes + [0]).withUnsafeBytes { strdup($0.baseAddress!.assumingMemoryBound(to: CChar.self)) }
        }
        defer { for bytes in storage { free(bytes) } }
        try storage.withUnsafeBufferPointer { try ConfigurationStorage.applyArguments(to: &config, arguments: $0) }
    }
}
