import Darwin
import Testing
@testable import Mistty
import SwiftUI

@Suite
struct ConfigTests {
    @Test func sessionCollectionsRemainValidAfterGenerationRelease() throws {
        weak var previous: OptionGeneration?
        func compile() throws -> SessionDefaults {
            let generation = try ConfigurationStorage.openGeneration(dark: false)
            previous = generation
            let source = "env = KEY=first\nenv = KEY=last\ninput = raw:hello\ninput = path:/tmp/fixture\n"
            try Array(source.utf8).withUnsafeBufferPointer { bytes in
                try ConfigurationStorage.loadText(bytes, path: .init(start: nil, count: 0), into: generation)
            }
            return ConfigurationStorage.project(generation).session
        }
        let result = try compile()
        #expect(previous == nil)
        #expect(result.environment == [.init(key: Array("KEY".utf8), value: Array("last".utf8))])
        #expect(result.inputs == [.init(path: false, bytes: Array("hello".utf8)), .init(path: true, bytes: Array("/tmp/fixture".utf8))])
    }

    @Test func inheritedFontFamiliesAndAxisResetsAreIndependent() throws {
        var generation = try ConfigurationStorage.openGeneration(dark: false)
        func load(_ text: String) throws {
            try Array(text.utf8).withUnsafeBufferPointer { bytes in
                try ConfigurationStorage.loadText(bytes, path: .init(start: nil, count: 0), into: generation)
            }
        }
        try load("font-family = Regular\nfont-variation = wght=500\nselection-word-chars = abc\n")
        try ConfigurationStorage.finalizeGeneration(&generation)
        try load("font-family-bold = Bold\nfont-variation =\nselection-word-chars =\n")
        let regular = ConfigurationStorage.descriptor("font-family").order
        let bold = ConfigurationStorage.descriptor("font-family-bold").order
        #expect(generation.strings[regular]?.items == [Array("Regular".utf8)])
        #expect(generation.strings[bold]?.items == [Array("Regular".utf8), Array("Bold".utf8)])
        #expect(generation.fontAxes[ConfigurationStorage.descriptor("font-variation").order]?.isEmpty == true)
        #expect(generation.boundaries == ConfigBoundaries())
    }

    @Test func profilesResolveOnlyInsideTheirOwnDomain() {
        let root = URL(fileURLWithPath: "/Profiles")
        for suffix in ["", ".debug"] {
            let identifier = "com.cjmvpu.mistty" + suffix
            func path(_ kind: ConfigurationPath) -> String {
                kind.supportURL(bundleIdentifier: identifier, root: root).path
            }
            #expect(path(.settings) == "/Profiles/\(identifier)/Settings/settings.json")
            #expect(path(.themes) == "/Profiles/\(identifier)/themes")
        }
    }

    @Test func launchSelectsOnlyOneRegisteredCommandAndHonorsExecutionBoundary() {
        let commands = ["help", "version", "list-themes"]
        func select(_ arguments: String...) -> TerminalRuntime.Launch { TerminalRuntime.Launch.select(arguments, commands: commands) }
        #expect(select("mistty", "-e", "tool", "+unknown") == .application)
        #expect(select("mistty", "-h", "--font-size=12") == .command(0))
        #expect(select("mistty", "+list-themes", "--help") == .command(2))
        #expect(select("mistty", "+help", "--version") == .command(1))
        #expect(select("mistty", "+unknown", "--version") == .invalid)
        #expect(select("mistty", "+help", "-e", "+help") == .invalid)
        #expect(select("mistty", "--font-size=12") == .application)
    }

    @Test func launchOverridesIgnoreOnlyTheExecutableAndPlusActions() {
        let contains = TerminalRuntime.ConfigHandle.hasConfigurationArguments
        #expect(!contains(["mistty"]))
        #expect(!contains(["mistty", "+list-fonts", "+demo"]))
        #expect(contains(["mistty", "+list-fonts", "--font-size=14"]))
        #expect(contains(["mistty", ""]))
        #expect(contains(["mistty", "-e", "/bin/sh"]))
    }

    @Test(arguments: [1, 2, 7, 4096]) func configurationBytesPreservePhysicalLinesAndValues(chunkSize: Int) {
        var bytes: [UInt8] = [0xef, 0xbb, 0xbf]
        bytes += Array("# ignored\r\n\n\t key = \"  a=".utf8)
        bytes += [0xff, 0, 35]
        bytes += Array("  \" \r\nflag\nreset = \n  # note\nlast=x=y".utf8)
        var values: [[UInt8]] = []
        var lines: [Int] = []
        var separators: [Int?] = []
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: ConfigurationText.maximumLineBytes + 5) { scratch in
            var scanner = ConfigurationText.Scanner(scratch: scratch, stripBOM: true)
            bytes.withUnsafeBufferPointer { source in
                for index in stride(from: 0, to: source.count, by: chunkSize) {
                    let end = min(index + chunkSize, source.count)
                    let status = scanner.feed(.init(rebasing: source[index..<end]), eof: end == source.count) { argument, line, separator in
                        values.append(Array(argument))
                        lines.append(line)
                        separators.append(separator)
                        return true
                    }
                    #expect(status == .complete)
                }
                #expect(scanner.feed(.init(start: nil, count: 0), eof: true) { _, _, _ in false } == .complete)
            }
        }
        let binary = Array("--key=  a=".utf8) + [0xff, 0, 35] + Array("  ".utf8)
        #expect(values == [binary, Array("--flag".utf8), Array("--reset=".utf8), Array("--last=x=y".utf8)])
        #expect(lines == [3, 4, 5, 7])
        #expect(separators == [5, nil, 7, 6])
    }

    @Test func themeReadsAcrossBuffersAndPreservesItsBorrowedDescriptor() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let first = Array("\u{feff}title=literal\n".utf8)
        let last = Array("title = \"  終端  \"\r\nflag".utf8)
        var data = Data(first + [35] + Array(repeating: 32, count: 4092 - first.count) + [10])
        data.append(contentsOf: last)
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var arguments: [[UInt8]] = []
        var lines: [Int] = []
        let result = ConfigurationText.parse(bytes: .init(start: nil, count: 0), fd: handle.fileDescriptor) { bytes, line, _ in
            arguments.append(Array(bytes))
            lines.append(line)
            return true
        }
        #expect(result == .complete)
        #expect(lines == [1, 3, 4])
        #expect(arguments == ["--\u{feff}title=literal", "--title=  終端  ", "--flag"].map { Array($0.utf8) })
        #expect(try handle.offset() == UInt64(data.count))
    }

    @MainActor @Test func oversizedPhysicalLineStopsAfterAcceptedInputAndKeepsTheOriginalSource() throws {
        let accepted = String(repeating: "a", count: ConfigurationText.maximumLineBytes - 6)
        let text = "\u{FEFF}title=\(accepted)\n\nunknown-setting=1\n" + String(repeating: "x", count: ConfigurationText.maximumLineBytes + 1)
            + "\ntitle=ignored\n"
        let config = try #require(TerminalRuntime.ConfigHandle.load(data: Data(text.utf8), source: URL(fileURLWithPath: "/test/limits")))
        #expect(TerminalRuntime.Config(handle: config).title == accepted)
        #expect(config.settingsDiagnostics.map(\.key) == ["unknown-setting"])
        #expect(config.settingsDiagnostics.map(\.line) == [3])
        #expect(try config.sourceFiles().map(\.text) == [text])

        let input = Array("title=first\ntitle=second".utf8)
        var calls = 0
        #expect(input.withUnsafeBufferPointer { bytes in
            ConfigurationText.parse(bytes: bytes, fd: -1) { _, _, _ in calls += 1; return false }
        } == .assignmentFailed)
        #expect(calls == 1)
        #expect(ConfigurationText.parse(bytes: .init(start: nil, count: 0), fd: Int32.max) { _, _, _ in false } == .readFailed)
    }

    @MainActor @Test func compiledConfigurationKeepsAllDiagnosticsAndTheBytesItParsed() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = directory.appendingPathComponent("root:source")
        let child = directory.appendingPathComponent("child")
        let parentText = "config-file = child\n"
        let childText = (1...35).map { "bad-option-\($0) = value\n" }.joined() + "title = Original\n"
        try parentText.write(to: root, atomically: true, encoding: .utf8)
        try childText.write(to: child, atomically: true, encoding: .utf8)
        let parsed = try #require(TerminalRuntime.ConfigHandle.load(data: Data(parentText.utf8), source: root))
        try "title = Replaced\n".write(to: child, atomically: true, encoding: .utf8)
        let layers = try parsed.sourceFiles()
        // The caller supplies the root label. Resolving an include records its physical file path.
        let physicalPath = try #require(realpath(child.path, nil))
        defer { free(physicalPath) }
        let includedPath = String(cString: physicalPath)
        #expect(layers.map(\.path) == [root.path, includedPath])
        #expect(layers.map(\.text) == [parentText, childText])
        let diagnostics = parsed.settingsDiagnostics
        #expect(diagnostics.map(\.key) == (1...35).map { "bad-option-\($0)" })
        #expect(diagnostics.map(\.line) == (1...35).map { UInt($0) })
        #expect(diagnostics.allSatisfy { $0.source == includedPath })
        #expect(TerminalRuntime.Config(handle: parsed).title == "Original")
    }

    @MainActor @Test func nestedIncludesResolveRelativeResourcesAndSkipMissingOptionalFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let nested = directory.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let resource = directory.appendingPathComponent("bell.aiff")
        try Data().write(to: resource)
        let child = nested.appendingPathComponent("child")
        let deep = nested.appendingPathComponent("deep")
        try "config-file = ?absent\nconfig-file = deep\n".write(to: child, atomically: true, encoding: .utf8)
        try "bell-audio-path = ../bell.aiff\ntitle = Grandchild\n".write(to: deep, atomically: true, encoding: .utf8)
        let root = directory.appendingPathComponent("root")
        let parsed = try #require(TerminalRuntime.ConfigHandle.load(data: Data("config-file = nested/child\n".utf8), source: root))
        #expect(parsed.settingsDiagnostics.isEmpty)
        #expect(TerminalRuntime.Config(handle: parsed).title == "Grandchild")
        let physical = try #require(realpath(resource.path, nil))
        defer { free(physical) }
        #expect(parsed.formattedEntry("bell-audio-path").contains(String(cString: physical)))
        #expect(try parsed.sourceFiles().map { URL(fileURLWithPath: $0.path).lastPathComponent } == ["root", "child", "deep"])
    }

    @MainActor @Test func nativeSettingsProjectionMatchesEveryPackagedDefault() throws {
        let fields = try SettingsField.catalogResult.get()
        let config = try #require(TerminalRuntime.ConfigHandle.load(at: "/dev/null", finalize: false))
        #expect(config.formattedEntry("font-size\0extra").isEmpty)
        for field in fields {
            #expect(config.formattedEntry(field.key) == field.defaults, "Default for \(field.key)")
        }
    }

    @MainActor @Test func settingsEqualityPreservesBytesAndIgnoresSourceRouting() throws {
        let url = URL(fileURLWithPath: "/tmp/test-config")
        func parse(_ text: String) throws -> TerminalRuntime.ConfigHandle {
            try #require(TerminalRuntime.ConfigHandle.load(data: Data(text.utf8), source: url))
        }
        let initial = try parse("title = café\nconfig-default-files = false\n")
        #expect(try initial.hasSameSettings(as: parse("title = café\n")))
        #expect(try !initial.hasSameSettings(as: parse("title = cafe\u{301}\n")))
        #expect(try !initial.hasSameSettings(as: parse("title = café\nfont-size = 22\n")))
        #expect(try !initial.hasSameSettings(as: parse("title = café\nkeybind = clear\n")))
    }

    @Test func defaultSettingsIgnoreAdjacentTextAndReportUnreadableRecords() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let settings = directory.appendingPathComponent("settings.json")
        try Data("title = Ignored".utf8).write(to: directory.appendingPathComponent("config.mistty"))
        func read() -> (ConfigurationFile.UserSource, String)? {
            var events: [(ConfigurationFile.UserSource, String)] = []
            ConfigurationFile.loadSettings(settings) { kind, _, bytes in
                events.append((kind, String(bytes: bytes, encoding: .utf8)!))
            }
            #expect(events.count <= 1)
            return events.first
        }
        #expect(read() == nil)
        try Data().write(to: settings)
        let empty = try #require(read())
        #expect(empty.0 == .record && empty.1.isEmpty)
        let handle = try FileHandle(forWritingTo: settings)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(ConfigurationFile.maximumRecordBytes + 1))
        let oversized = try #require(read())
        #expect(oversized.0 == .diagnostic && oversized.1 == "unable to read application settings: error.StreamTooLong")
    }

    @Test func nativeBindingDefaultsAndActionOperands() throws {
        let defaults = NativeBindingSet(preset: true)
        let entries = defaults.root.table.entries.values
        #expect(entries.count == 91)
        #expect(entries.filter { $0.flags.contains(.performable) }.count == 21)
        func parse(_ line: String) throws -> ParsedBindingAction {
            try #require(ParsedBindingAction(Array(line.utf8)))
        }
        for (line, name) in [("open_config", "open_config:os_open"), ("new_split", "new_split:auto"),
                             ("goto_split:top", "goto_split:up"), ("write_selection_file:paste", "write_selection_file:paste,plain"),
                             ("goto_tab:01_2", "goto_tab:12"), ("resize_split:left,007", "resize_split:left,7")] {
            let parsed = try parse(line)
            #expect(parsed.canonical == Array(name.utf8))
        }
        let raw = try parse(#"text:\x00\u{4e2d}"#)
        #expect(raw.command.text == [0, 0xe4, 0xb8, 0xad])
        let resize = try parse("resize_split:right,65535")
        #expect(resize.command.option == 3 && resize.command.value == 65535)
        for line in ["new_tab:", "new_split:", "resize_split:up,65536", "jump_to_prompt:32768",
                     "cursor_key:x", "scroll_to_row:-1", "write_screen_file:open,vt,html"] {
            #expect(ParsedBindingAction(Array(line.utf8)) == nil)
        }
    }

    @Test func replayPreservesPaletteCommandBoundariesAndWarningsAcrossAppearanceChanges() throws {
        let source = try ConfigurationStorage.openGeneration(dark: false)
        let original = source.palette
        func append(_ kind: ReplayKind, _ value: String) {
            Array(value.utf8).withUnsafeBufferPointer { bytes in
                source.replay.append(kind, payload: bytes)
            }
        }
        append(ReplayKind.argument, "--title=light")
        original[9 * 4] = 23
        original[9 * 4 + 1] = 45
        original[9 * 4 + 2] = 67
        original[256 * 4 + 1] |= 2
        source.replay.sealTheme(dark: false, palette: UnsafeBufferPointer(original))
        append(ReplayKind.command, "")
        append(ReplayKind.argument, "echo")
        append(ReplayKind.warning, "after command")
        append(ReplayKind.argument, "")
        append(ReplayKind.argument, "--title=argument")

        let dark = try ConfigurationStorage.openGeneration(dark: true)
        let light = try ConfigurationStorage.openGeneration(dark: false)
        try ConfigurationStorage.restore(source.replay, from: 0, dark: true, into: dark)
        try ConfigurationStorage.restore(dark.replay, from: 0, dark: false, into: light)
        #expect(!original.elementsEqual(dark.palette))
        #expect(original.elementsEqual(light.palette))
        for config in [dark, light] {
            let slot = ConfigurationStorage.fieldAddress("initial-command", in: config)
            let command = slot.load(as: LaunchCommand.self)
            let words = UnsafeBufferPointer(start: command.arguments, count: command.count).map {
                String(bytes: UnsafeBufferPointer(start: $0.bytes, count: $0.count), encoding: .utf8)
            }
            #expect(words == ["echo", "", "--title=argument"])
            let messages = ConfigurationStorage.diagnostics(config).pointee
            try #require(messages.count == 1)
            #expect(String(cString: messages.entries[0].detail) == "after command")
        }
    }

    @Test func nativeBindingDefinitionKeepsTriggerPrecedenceAndActionBytes() {
        func parse(_ line: String) -> Bool {
            Array(line.utf8).withUnsafeBufferPointer { input in
                BindingDefinition.read(input) { row in
                    #expect(row.flags == 8)
                    #expect(row.triggers.count == 2)
                    #expect(row.action.elementsEqual("text:==+x".utf8))
                    #expect(!row.chain)
                    return true
                }
            }
        }
        #expect(parse("performable:unconsumed:super++>ctrl+==text:==+x"))
        for invalid in ["all:all:a=quit", "unconsumed:unconsumed:a=quit", "global:chain=undo", "ctrl+a"] {
            let ok = Array(invalid.utf8).withUnsafeBufferPointer { BindingDefinition.read($0) { _ in true } }
            #expect(!ok)
        }
    }

    @Test func bindingNodesReleaseOnTableResetAndGenerationDisposal() throws {
        var generation: OptionGeneration? = try ConfigurationStorage.openGeneration(dark: false)
        func configure(_ row: String) -> Int32 {
            Array(row.utf8).withUnsafeBufferPointer { NativeBindingSet.configure($0, in: generation!) }
        }

        weak let defaults = generation!.bindings.root.index
        #expect(defaults != nil)
        #expect(configure("clear") == 0)
        #expect(defaults == nil)
        #expect(configure("mode/a>b=undo") == 0)
        #expect(configure("chain=redo") == 0)
        let mode = Array("mode".utf8)
        weak let named = generation!.bindings.tables[mode]
        weak let child = named?.table.entries.values.first?.branch
        weak let chain = child?.table.entries.values.first
        #expect(named != nil && child != nil)
        #expect(chain?.actions.map(\.kind) == [.undo, .redo])
        #expect(configure("mode/") == 0)
        #expect(chain == nil && child == nil && named == nil)
        #expect(generation!.bindings.tables[mode]?.table.entries.isEmpty == true)
        #expect(configure("f1=quit") == 0)
        weak let finalNode = generation!.bindings.root.index
        #expect(finalNode != nil)
        generation = nil
        #expect(finalNode == nil)
    }

    @MainActor @Test func shortcutsUseEffectiveRootBindingsAndPinnedUnicodeFolding() throws {
        let longText = String(repeating: "long", count: 100)
        let config = try TemporaryConfig("""
        keybind = clear
        keybind = global:super+key_a=new_window
        keybind = ctrl+ß=goto_tab:2
        keybind = ctrl+h>j=close_surface
        keybind = performable:ctrl+p=next_tab
        keybind = alt+t=text:\(longText)
        """)
        let keys = try #require(config.keyBindings)
        func matches(_ key: TerminalRuntime.Input.Key, text: String? = nil, mods: TerminalRuntime.Input.Mods = [], unshifted: UInt32 = 0,
                     action: TerminalRuntime.Input.Action = .press) -> Bool {
            TerminalRuntime.Input.KeyEvent(key: key, action: action, text: text, mods: mods, consumedMods: mods,
                                   unshiftedCodepoint: unshifted).withInputKey { keys.matches($0) }
        }
        #expect(config.errors.isEmpty)
        #expect(keys.hasGlobal)
        #expect(matches(.a, mods: [.super, .caps]))
        #expect(!matches(.a, mods: .super, action: .release))
        #expect(matches(.f9, text: "ẞ", mods: .ctrl, action: .repeat))
        #expect(matches(.f9, text: "xy", mods: .ctrl, unshifted: 0x1E9E))
        #expect(!matches(.f9, text: "ss", mods: .ctrl))
        #expect(matches(.f9, text: "H", mods: .ctrl))
        #expect(matches(.f9, text: "p", mods: .ctrl))
        #expect(config.keyboardShortcut(for: "close_surface") == nil)
        #expect(config.keyboardShortcut(for: "next_tab") == nil)
        #expect(config.keyboardShortcut(for: "goto_tab:02") == config.keyboardShortcut(for: "goto_tab:2"))
        #expect(config.keyboardShortcut(for: "goto_tab:2") != nil)
        #expect(config.keyboardShortcut(for: "text:\(longText)") == .init("t", modifiers: .option))

        try config.reload("keybind = clear\nkeybind = catch_all=ignore")
        let replaced = try #require(config.keyBindings)
        #expect(!replaced.hasGlobal)
        #expect(TerminalRuntime.Input.KeyEvent(key: .f9, mods: .alt).withInputKey { replaced.matches($0) })
        #expect(TerminalRuntime.Input.KeyEvent(key: .f9, action: .release).withInputKey { !replaced.matches($0) })
        #expect(keys.hasGlobal)
        #expect(keys.trigger(for: "goto_tab:02").key.code == 0x00DF)
        #expect(replaced.trigger(for: "goto_tab:2").key.code == 0)
    }

    @MainActor @Test func appKeyDispatchChecksTheWholeChainBeforeRunningLocalActions() throws {
        let source = try TemporaryConfig("""
        keybind = clear
        keybind = f1=ignore
        keybind = f2=undo
        keybind = chain=toggle_readonly
        keybind = global:f3=redo
        keybind = chain=toggle_readonly
        keybind = f4>f5=ignore
        """)
        #expect(source.errors.isEmpty)
        let table = try #require(source.keyBindings)
        var effects: [String] = []
        func dispatch(_ key: TerminalRuntime.Input.Key, focused: Bool, phase: TerminalRuntime.Input.Action = .press) -> Bool {
            TerminalRuntime.Input.KeyEvent(key: key, action: phase).withInputKey { input in
                table.dispatch(input, focused: focused) { action in
                    switch action {
                    case .ignore: effects.append("ignore")
                    case let .application(tag): effects.append(tag == ActionKind.redo ? "redo" : "app")
                    case .surface: effects.append("surface")
                    }
                }
            }
        }
        #expect(!dispatch(.f1, focused: false))
        #expect(!dispatch(.f2, focused: true))
        #expect(!dispatch(.f4, focused: true))
        #expect(!dispatch(.f3, focused: true, phase: .release))
        #expect(effects.isEmpty)
        #expect(dispatch(.f1, focused: true, phase: .repeat))
        #expect(dispatch(.f3, focused: false))
        #expect(effects == ["ignore", "redo", "surface"])
    }

    // MARK: - Boolean Properties

    @Test func initialWindowDefaultsToTrue() throws {
        let config = try TemporaryConfig("")
        #expect(config.initialWindow == true)
    }

    @Test func initialWindowSetToFalse() throws {
        let config = try TemporaryConfig("initial-window = false")
        #expect(config.initialWindow == false)
    }

    @Test func quitAfterLastWindowClosedDefaultsToFalse() throws {
        let config = try TemporaryConfig("")
        #expect(config.shouldQuitAfterLastWindowClosed == false)
    }

    @Test func quitAfterLastWindowClosedSetToTrue() throws {
        let config = try TemporaryConfig("quit-after-last-window-closed = true")
        #expect(config.shouldQuitAfterLastWindowClosed == true)
    }

    @Test func windowStepResizeDefaultsToFalse() throws {
        let config = try TemporaryConfig("")
        #expect(config.window.stepResize == false)
    }

    @Test func focusFollowsMouseDefaultsToFalse() throws {
        let config = try TemporaryConfig("")
        #expect(config.window.focusFollowsMouse == false)
    }

    @Test func focusFollowsMouseSetToTrue() throws {
        let config = try TemporaryConfig("focus-follows-mouse = true")
        #expect(config.window.focusFollowsMouse == true)
    }

    @Test func windowDecorationsDefaultsToTrue() throws {
        let config = try TemporaryConfig("")
        #expect(config.windowDecorations == true)
    }

    @Test func windowDecorationsNone() throws {
        let config = try TemporaryConfig("window-decoration = none")
        #expect(config.windowDecorations == false)
    }

    @Test func macosWindowShadowDefaultsToTrue() throws {
        let config = try TemporaryConfig("")
        #expect(config.macosWindowShadow == true)
    }

    @Test func maximizeDefaultsToFalse() throws {
        let config = try TemporaryConfig("")
        #expect(config.window.maximize == false)
    }

    @Test func maximizeSetToTrue() throws {
        let config = try TemporaryConfig("maximize = true")
        #expect(config.window.maximize == true)
    }

    // MARK: - String / Optional String Properties

    @Test func titleDefaultsToNil() throws {
        let config = try TemporaryConfig("")
        #expect(config.title == nil)
    }

    @Test func titleSetToCustomValue() throws {
        let config = try TemporaryConfig("title = My Terminal")
        #expect(config.title == "My Terminal")
    }

    @Test func windowTitleFontFamilyDefaultsToNil() throws {
        let config = try TemporaryConfig("")
        #expect(config.window.titleFontFamily == nil)
    }

    @Test func windowTitleFontFamilySetToValue() throws {
        let config = try TemporaryConfig("window-title-font-family = Menlo")
        #expect(config.window.titleFontFamily == "Menlo")
    }

    // MARK: - Enum Properties

    @Test func macosTitlebarStyleDefaultsToHidden() throws {
        let config = try TemporaryConfig("")
        #expect(config.macosTitlebarStyle == .hidden)
    }

    @Test(arguments: [
        ("native", TerminalRuntime.Config.MacOSTitlebarStyle.native),
        ("transparent", TerminalRuntime.Config.MacOSTitlebarStyle.transparent),
        ("tabs", TerminalRuntime.Config.MacOSTitlebarStyle.tabs),
        ("hidden", TerminalRuntime.Config.MacOSTitlebarStyle.hidden),
    ])
    func macosTitlebarStyleValues(raw: String, expected: TerminalRuntime.Config.MacOSTitlebarStyle) throws {
        let config = try TemporaryConfig("macos-titlebar-style = \(raw)")
        #expect(config.macosTitlebarStyle == expected)
    }

    @Test func resizeOverlayDefaultsToAfterFirst() throws {
        let config = try TemporaryConfig("")
        #expect(config.resizeOverlay == .after_first)
    }

    @Test(arguments: [
        ("always", TerminalRuntime.Config.ResizeOverlay.always),
        ("never", TerminalRuntime.Config.ResizeOverlay.never),
        ("after-first", TerminalRuntime.Config.ResizeOverlay.after_first),
    ])
    func resizeOverlayValues(raw: String, expected: TerminalRuntime.Config.ResizeOverlay) throws {
        let config = try TemporaryConfig("resize-overlay = \(raw)")
        #expect(config.resizeOverlay == expected)
    }

    @Test func resizeOverlayPositionDefaultsToCenter() throws {
        let config = try TemporaryConfig("")
        #expect(config.resizeOverlayPosition == .center)
    }

    @Test func macosWindowButtonsDefaultsToVisible() throws {
        let config = try TemporaryConfig("")
        #expect(config.macosWindowButtons == .visible)
    }

    @Test func scrollbarDefaultsToSystem() throws {
        let config = try TemporaryConfig("")
        #expect(config.scrollbar == .system)
    }

    @Test func scrollbarSetToNever() throws {
        let config = try TemporaryConfig("scrollbar = never")
        #expect(config.scrollbar == .never)
    }

    // MARK: - Numeric Properties

    @Test func backgroundOpacityDefaultsToOne() throws {
        let config = try TemporaryConfig("")
        #expect(config.backgroundOpacity == 1.0)
    }

    @Test func backgroundOpacitySetToCustom() throws {
        let config = try TemporaryConfig("background-opacity = 0.5")
        #expect(config.backgroundOpacity == 0.5)
    }

    @Test func windowPositionDefaultsToNil() throws {
        let config = try TemporaryConfig("")
        #expect(config.window.positionX == nil)
        #expect(config.window.positionY == nil)
    }

    // MARK: - Config Loading

    @Test func loadedIsTrueForValidConfig() throws {
        let config = try TemporaryConfig("")
        #expect(config.loaded == true)
    }

    @Test func unfinalizedConfigIsLoaded() throws {
        let config = try TemporaryConfig("", finalize: false)
        #expect(config.loaded == true)
    }

    @Test func reloadConfig() throws {
        let config = try TemporaryConfig("background-opacity = 0.5")
        #expect(config.backgroundOpacity == 0.5)

        try config.reload("background-opacity = 0.7")
        #expect(config.backgroundOpacity == 0.7)
    }

    @Test func removedUpdaterOptionsAreRejected() throws {
        let config = try TemporaryConfig("auto-update = check\nauto-update-channel = stable")
        #expect(config.errors.count == 2)
    }

    @Test func errorsEmptyForValidConfig() throws {
        let config = try TemporaryConfig("")
        #expect(config.errors.isEmpty)
    }

    @Test func errorsReportedForInvalidConfig() throws {
        let config = try TemporaryConfig("not-a-real-key = value")
        #expect(!config.errors.isEmpty)
    }

    @Test func diagnosticsAreReplacedAfterReload() throws {
        let config = try TemporaryConfig("not-a-real-key = value")
        #expect(config.errors.count == 1)
        #expect(config.errors[0].contains("not-a-real-key"))
        try config.reload("title = Valid configuration")
        #expect(config.errors.isEmpty)
        #expect(config.title == "Valid configuration")
    }

    // MARK: - Multiple Config Lines

    @Test func multipleConfigValues() throws {
        let config = try TemporaryConfig("""
        initial-window = false
        quit-after-last-window-closed = true
        maximize = true
        focus-follows-mouse = true
        """)
        #expect(config.initialWindow == false)
        #expect(config.shouldQuitAfterLastWindowClosed == true)
        #expect(config.window.maximize == true)
        #expect(config.window.focusFollowsMouse == true)
    }

    // MARK: - Keybind

    @Test func windowSnapshotSurvivesReloadAndHandleRelease() throws {
        var config: TemporaryConfig? = try TemporaryConfig("""
        window-position-x = 120
        window-position-y = 80
        window-title-font-family = Snapshot Font
        focus-follows-mouse = true
        maximize = true
        """)
        let before = try #require(config?.window)
        try config?.reload("window-step-resize = true")
        let after = try #require(config?.window)
        config = nil
        #expect(before.positionX == 120)
        #expect(before.positionY == 80)
        #expect(before.titleFontFamily == "Snapshot Font")
        #expect(before.focusFollowsMouse)
        #expect(before.maximize)
        #expect(!before.stepResize)
        #expect(after.positionX == nil)
        #expect(after.positionY == nil)
        #expect(after.titleFontFamily == nil)
        #expect(!after.focusFollowsMouse)
        #expect(!after.maximize)
        #expect(after.stepResize)
    }

    @Test func invalidWindowValueKeepsDiagnosticsAndOtherSnapshotValues() throws {
        let config = try TemporaryConfig("window-position-x = invalid\nfocus-follows-mouse = true")
        #expect(!config.errors.isEmpty)
        #expect(config.window.positionX == nil)
        #expect(config.window.focusFollowsMouse)
        try config.reload("window-position-x = 24")
        #expect(config.errors.isEmpty)
        #expect(config.window.positionX == 24)
        #expect(!config.window.focusFollowsMouse)
    }

    @MainActor @Test
    func uppercasedLetterShouldBeNormalized() throws {
        let config = try TemporaryConfig("""
        keybind=cmd+L=goto_split:left
        """)
        let shortcut = try #require(config.keyboardShortcut(for: "goto_split:left"))
        #expect(shortcut == .init("l", modifiers: [.command]))

        let config2 = try TemporaryConfig("""
        keybind=cmd+Ä=goto_split:left
        """)
        let shortcut2 = try #require(config2.keyboardShortcut(for: "goto_split:left"))
        #expect(shortcut2 == .init("ä", modifiers: [.command]))
    }

    @MainActor @Test
    func emptyConfigShouldBeHaveDefaultShortcut() throws {
        let config = try TemporaryConfig("")
        let newWindow = try #require(config.keyboardShortcut(for: "new_window"))
        #expect(newWindow == .init("n", modifiers: [.command]))
        let gotoToNextSplit = try #require(config.keyboardShortcut(for: "goto_split:next"))
        #expect(gotoToNextSplit == .init("]", modifiers: [.command]))
    }
}
