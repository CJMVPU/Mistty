import AppKit
import Testing
@testable import Mistty

@MainActor struct SettingsThemeBranchTests {
    private func withSource(_ body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root.appendingPathComponent("config.mistty"))
    }

    @Test func lookupUsesTheFirstRegularThemeAndClosesItsDescriptorWhenApplicationFails() throws {
        try withSource { source in
            let base = source.deletingLastPathComponent()
            let user = base.appendingPathComponent("user")
            let resources = base.appendingPathComponent("resources")
            let name = "Shared Theme"
            let userFile = user.appendingPathComponent(name)
            let bundleFile = resources.appendingPathComponent(name)
            for root in [user, resources] { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
            try Data().write(to: userFile)
            try Data("foreground = #ffffff".utf8).write(to: bundleFile)
            var descriptor: Int32 = -1
            var opened: [[UInt8]] = []
            var diagnostics: [[UInt8]] = []
            func lookup(_ succeed: Bool) -> Bool {
                ConfigurationTheme.load(Array(name.utf8)) { location in
                    Array((location == .user ? user : resources).path.utf8)
                } visit: { path, fd in
                    descriptor = fd
                    opened.append(path)
                    return succeed
                } report: { message in
                    diagnostics.append(message)
                    return succeed
                }
            }
            #expect(!lookup(false))
            #expect(opened == [Array(userFile.path.utf8)])
            #expect(fcntl(descriptor, F_GETFD) == -1 && errno == EBADF)
            try FileManager.default.removeItem(at: userFile)
            #expect(lookup(true))
            #expect(opened.last == Array(bundleFile.path.utf8))
            try FileManager.default.createSymbolicLink(at: userFile, withDestinationURL: resources)
            #expect(!lookup(false))
            #expect(diagnostics == [Array("not reading theme from \"Shared Theme\": it is a directory".utf8)])
            #expect(opened.count == 2)
        }
    }

    @Test func invalidThemePathReportsTypeWithoutWaitingForAPipeWriter() throws {
        try withSource { source in
            let path = source.deletingLastPathComponent().appendingPathComponent("theme.fifo").path
            try #require(mkfifo(path, 0o600) == 0)
            let config = try #require(TerminalRuntime.ConfigHandle.load(data: Data("theme = \(path)".utf8), source: source))
            #expect(config.errors == ["not reading theme from \"\(path)\": it is a named_pipe"])
        }
    }

    @Test func pickerUsesTheSamePackagedThemesAsStartup() throws {
        let paths = ConfigurationTheme.directories
        let bundled = try #require(paths.last)
        #expect(bundled.lastPathComponent == "themes")
        #expect(SettingsThemeCatalog.shared.load().contains("Dracula"))
    }

    @Test func editableThemePairRoundTripsQuotedCommasAndEscapes() throws {
        try withSource { source in
            let root = source.deletingLastPathComponent()
            let light = root.appendingPathComponent("Light, dawn").path
            let dark = root.appendingPathComponent("Dark \"dusk\"").path
            try "background = #111111".write(toFile: light, atomically: true, encoding: .utf8)
            try "background = #222222".write(toFile: dark, atomically: true, encoding: .utf8)
            let input = ThemeSelection.text(light: light, dark: dark, paired: true)
            let pair = SettingsThemeEditor.split(input)
            #expect(pair.0 == light && pair.1 == dark)
            let store = SettingsStore(directory: source.deletingLastPathComponent().appendingPathComponent("Settings"))
            let draft = SettingsStore.Input(values: ["theme": input])
            let evaluation = store.evaluate(draft)
            #expect(evaluation.diagnostics.isEmpty)
            #expect(evaluation.config?.formattedEntry("background") == "background = #111111\n")
            #expect(evaluation.darkConfig?.formattedEntry("background") == "background = #222222\n")
            let canonical = try #require(evaluation.values["theme"])
            #expect(canonical == input)
            let second = store.evaluate(.init(values: ["theme": canonical]))
            #expect(second.diagnostics.isEmpty)
            #expect(second.darkConfig?.formattedEntry("background") == "background = #222222\n")
            let same = ThemeSelection.text(light: light, dark: light, paired: false)
            let sameConfig = store.evaluate(.init(values: ["theme": same]))
            #expect(sameConfig.diagnostics.isEmpty)
            #expect(sameConfig.values["theme"] == same)
        }
    }

    @Test func themeColorsMatchSettingsSwatchesAndPersistedValues() throws {
        try withSource { source in
            let theme = source.deletingLastPathComponent().appendingPathComponent("Personal")
            try """
            background = LightGoldenrodYellow
            foreground = rgbi:0.5/1/0
            palette = 0xF=rgb:f/00/800
            cursor-color = cell-foreground
            bold-color = bright
            """.write(to: theme, atomically: true, encoding: .utf8)
            let store = SettingsStore(directory: source.deletingLastPathComponent().appendingPathComponent("Settings"))
            let input = SettingsStore.Input(values: ["theme": theme.path])
            _ = try #require(store.load(cli: false))
            let record = try store.read()
            _ = try store.save(input, revision: record.revision)
            #expect(try store.read().current.values["theme"] == theme.path)
            let config = try #require(store.load(cli: false))
            #expect(config.errors.isEmpty)
            let golden = try #require(SettingsScalarEditor.color("LightGoldenrodYellow")?.usingColorSpace(.sRGB))
            #expect(Int((golden.redComponent * 255).rounded()) == 250)
            #expect(Int((golden.greenComponent * 255).rounded()) == 250)
            #expect(Int((golden.blueComponent * 255).rounded()) == 210)
            #expect(config.formattedEntry("background") == "background = #fafad2\n")
            #expect(config.formattedEntry("foreground") == "foreground = #7fff00\n")
            #expect(config.formattedEntry("cursor-color") == "cursor-color = cell-foreground\n")
            #expect(config.formattedEntry("bold-color") == "bold-color = bright\n")
            #expect(SettingsField.byKey["background"]?.colorModes == [""])
            #expect(SettingsField.byKey["cursor-color"]?.colorModes == ["", "cell-foreground", "cell-background"])
            #expect(SettingsField.byKey["bold-color"]?.colorModes == ["", "bright"])
            #expect(SettingsScalarEditor.color("cell-foreground") == nil)
        }
    }

    @Test func rejectsInvalidDarkThemeBeforeSaving() throws {
        try withSource { source in
            let root = source.deletingLastPathComponent()
            let light = root.appendingPathComponent("Light")
            let dark = root.appendingPathComponent("Dark")
            try "background = #123456".write(to: light, atomically: true, encoding: .utf8)
            try "background = invalid".write(to: dark, atomically: true, encoding: .utf8)
            let store = SettingsStore(directory: source.deletingLastPathComponent().appendingPathComponent("Settings"))
            _ = try #require(store.load(cli: false))
            let before = try Data(contentsOf: store.url)
            let record = try store.read()
            var input = record.current
            input.values["theme"] = "light:\(light.path),dark:\(dark.path)"
            let evaluation = store.evaluate(input)
            #expect(evaluation.config?.formattedEntry("background") == "background = #123456\n")
            #expect(evaluation.diagnostics.contains { $0.source == dark.path && $0.key == "background" })
            #expect(throws: SettingsStore.Failure.self) { try store.save(input, revision: record.revision) }
            #expect(try Data(contentsOf: store.url) == before)
        }
    }

    @Test func bothValidThemesKeepDisplayedBranch() throws {
        try withSource { source in
            let root = source.deletingLastPathComponent()
            let light = root.appendingPathComponent("Light")
            let dark = root.appendingPathComponent("Dark")
            try "background = #123456".write(to: light, atomically: true, encoding: .utf8)
            try "background = #654321".write(to: dark, atomically: true, encoding: .utf8)
            let store = SettingsStore(directory: source.deletingLastPathComponent().appendingPathComponent("Settings"))
            let input = SettingsStore.Input(values: ["theme": "light:\(light.path),dark:\(dark.path)"])
            let result = store.evaluate(input)
            #expect(result.diagnostics.isEmpty)
            #expect(result.config?.formattedEntry("background") == "background = #123456\n")
            #expect(store.parse(input, dark: true)?.formattedEntry("background") == "background = #654321\n")
        }
    }

    @Test func invalidDarkThemeSeedPreservesOriginalAndDoesNotCreateRecord() throws {
        try withSource { source in
            let root = source.deletingLastPathComponent()
            let light = root.appendingPathComponent("Light")
            let dark = root.appendingPathComponent("Dark")
            try "background = #123456".write(to: light, atomically: true, encoding: .utf8)
            try "background = invalid".write(to: dark, atomically: true, encoding: .utf8)
            let original = Data("theme = light:\(light.path),dark:\(dark.path)\n".utf8)
            try original.write(to: source)
            let store = SettingsStore(directory: source.deletingLastPathComponent().appendingPathComponent("Settings"), seed: source)
            let config = try #require(store.load(cli: false))
            #expect(!config.errors.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: store.url.path))
            #expect(try Data(contentsOf: source) == original)
        }
    }

}
