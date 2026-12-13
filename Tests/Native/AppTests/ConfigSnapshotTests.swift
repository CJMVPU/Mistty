import AppKit
import Observation
import SwiftUI
import Synchronization
import Testing
@testable import Mistty

@MainActor struct ConfigSnapshotTests {
    @Test func frozenConfigSharesStyleUntilReplacement() throws {
        let handle = try #require(TerminalRuntime.ConfigHandle.load(at: "/dev/null", finalize: true))
        let current = TerminalRuntime.Config(handle: handle)
        let frozen = current.frozen()
        let style = try #require(current.withSessionSource { style, _, _, _ in style })
        current.replace(with: try #require(TerminalRuntime.ConfigHandle.load(at: "/dev/null", finalize: true)))
        let original = try #require(frozen.withSessionSource { style, _, _, _ in style })
        let replacement = try #require(current.withSessionSource { style, _, _, _ in style })
        #expect(style === original)
        #expect(style !== replacement)
    }

    @Test(arguments: [UInt32(0), 1, 250, 2_500, UInt32.max])
    func abnormalExitRuntimeUsesIntegerStorage(_ milliseconds: UInt32) throws {
        let config = try TemporaryConfig("abnormal-command-exit-runtime = \(milliseconds)")
        #expect(config.errors.isEmpty)
        #expect(config.snapshot.abnormalCommandExitRuntime == .milliseconds(milliseconds))
        try config.reload("abnormal-command-exit-runtime = 0")
        #expect(config.snapshot.abnormalCommandExitRuntime == .zero)
    }

    @Test func windowAppearanceUsesEffectiveBlurAndTypedDecoration() throws {
        let config = try TemporaryConfig("background-blur = 1\nwindow-decoration = none")
        #expect(config.errors.isEmpty)
        #expect(config.snapshot.backgroundBlur == .radius(20))
        #expect(!config.snapshot.windowDecorations)
        try config.reload("background-blur = 0x01\nwindow-decoration = server")
        #expect(config.snapshot.backgroundBlur == .radius(1))
        #expect(config.snapshot.windowDecorations)
        try config.reload("background-blur = 00\nwindow-decoration = F")
        #expect(config.snapshot.backgroundBlur == .disabled)
        #expect(!config.snapshot.windowDecorations)
        try config.reload("background-blur = macos-glass-clear\nwindow-decoration = client")
        #expect(config.snapshot.backgroundBlur.isGlassStyle)
        #expect(config.snapshot.backgroundBlur.radius == nil)
        #expect(config.snapshot.windowDecorations)
        try config.reload("background-blur = macos-glass-regular\nbackground-blur = \nwindow-decoration = none\nwindow-decoration = ")
        #expect(config.snapshot.backgroundBlur == .disabled)
        #expect(config.snapshot.windowDecorations)
    }

    @Test func quickTerminalSizeMapsParsedAxesToScreenPoints() throws {
        let defaults = QuickTerminalSize()
        let landscape = CGSize(width: 1001, height: 715)
        let portrait = CGSize(width: 715, height: 1001)
        let square = CGSize(width: 900, height: 900)
        #expect(defaults.calculate(position: .top, screenDimensions: landscape) == CGSize(width: 1001, height: 400))
        #expect(defaults.calculate(position: .right, screenDimensions: landscape) == CGSize(width: 400, height: 715))
        #expect(defaults.calculate(position: .center, screenDimensions: landscape) == CGSize(width: 800, height: 400))
        #expect(defaults.calculate(position: .center, screenDimensions: portrait) == CGSize(width: 400, height: 800))
        #expect(defaults.calculate(position: .center, screenDimensions: square) == CGSize(width: 800, height: 400))

        let config = try TemporaryConfig("quick-terminal-size = 0x1.9p+5%,4__2px")
        #expect(config.errors.isEmpty)
        let size = config.snapshot.quickTerminalSize
        for position in [QuickTerminalPosition.top, .bottom] {
            #expect(size.calculate(position: position, screenDimensions: landscape) == CGSize(width: 42, height: 357.5))
        }
        for position in [QuickTerminalPosition.left, .right, .center] {
            #expect(size.calculate(position: position, screenDimensions: landscape) == CGSize(width: 500.5, height: 42))
        }
        #expect(size.calculate(position: .center, screenDimensions: portrait) == CGSize(width: 42, height: 500.5))
    }

    @Test func snapshotOwnsStringsCommandsAndDiagnosticsAfterReloadAndRelease() async throws {
        var config: TemporaryConfig? = try TemporaryConfig("""
        title = 配置第一代
        window-title-font-family = Snapshot Font
        background = #123456
        background-opacity = 0.4
        quick-terminal-size = 45%,70%
        nonexistent-snapshot-key = true
        """)
        let before = config!.snapshot
        try config!.reload("title = Second generation\nbackground-opacity = 0.8")
        let after = config!.snapshot
        config = nil

        // Crossing actors verifies that the value contains no live core/UI resource.
        let detached = await Task.detached { before }.value
        #expect(detached.title == "配置第一代")
        #expect(detached.window.titleFontFamily == "Snapshot Font")
        #expect(detached.backgroundColor == Color(red: 0x12 / 255.0, green: 0x34 / 255.0, blue: 0x56 / 255.0))
        #expect(detached.backgroundOpacity == 0.4)
        #expect(!detached.commandPaletteEntries.isEmpty)
        #expect(detached.commandPaletteEntries.map(\.action) == after.commandPaletteEntries.map(\.action))
        let command = try #require(detached.commandPaletteEntries.first { $0.action == "goto_split:right" })
        #expect(command.title == TerminalRuntime.Command.localizedText("Focus Split: Right", builtIn: true))
        #expect(command.description == TerminalRuntime.Command.localizedText(
            "Focus the split to the right, if it exists.", builtIn: true))
        #expect(command.action == "goto_split:right")
        #expect(command.actionKey == "goto_split")
        #expect(detached.errors.count == 1)
        #expect(detached.errors.contains { $0.contains("nonexistent-snapshot-key") })
        #expect(detached.quickTerminalSize.calculate(position: .top,
                                                    screenDimensions: CGSize(width: 1000, height: 1000)) ==
                CGSize(width: 700, height: 450))
        #expect(after.title == "Second generation")
        #expect(after.backgroundOpacity == 0.8)
        #expect(after.errors.isEmpty)
    }

    @Test func diagnosticBatchesPreserveEverySourceLineInOrder() throws {
        let keys = (0..<67).map { "unrecognized-diagnostic-key-\($0)-end" }
        let config = try TemporaryConfig(keys.map { "\($0) = true" }.joined(separator: "\n"))
        let errors = config.snapshot.errors
        #expect(errors.count == keys.count)
        for (error, key) in zip(errors, keys) {
            #expect(error.contains(key))
        }
    }

    @Test func replacingConfigReleasesOldHandleEvenWhileSnapshotLives() throws {
        var handle = TerminalRuntime.ConfigHandle.load(at: "/dev/null", finalize: true)
        try #require(handle != nil)
        weak let oldHandle = handle
        let config = TerminalRuntime.Config(handle: handle)
        let snapshot = config.snapshot
        handle = nil
        #expect(oldHandle != nil)
        config.replace(with: try #require(TerminalRuntime.ConfigHandle.load(at: "/dev/null", finalize: true)))
        #expect(oldHandle == nil)
        #expect(snapshot.loaded)
        #expect(!snapshot.commandPaletteEntries.isEmpty)
    }

    @Test func coreBorrowKeepsItsGenerationAliveAcrossSynchronousReplacement() throws {
        var handle = TerminalRuntime.ConfigHandle.load(at: "/dev/null", finalize: true)
        try #require(handle != nil)
        weak let original = handle
        let config = TerminalRuntime.Config(handle: handle)
        handle = nil
        let replacement = try #require(TerminalRuntime.ConfigHandle.load(at: "/dev/null", finalize: true))
        let preserved = config.withOptionBuffer { value in
            config.replace(with: replacement)
            #expect(original != nil, "A synchronous callback may replace the native owner")
            return original?.value === value
        }
        #expect(preserved == true)
        #expect(original == nil, "The borrow must not retain the old generation after returning")
        #expect(config.config === replacement.value)
    }

    @Test func coreBorrowReleasesItsGenerationAfterThrowingCallback() throws {
        var handle = TerminalRuntime.ConfigHandle.load(at: "/dev/null", finalize: true)
        try #require(handle != nil)
        weak let original = handle
        let config = TerminalRuntime.Config(handle: handle)
        handle = nil
        let replacement = try #require(TerminalRuntime.ConfigHandle.load(at: "/dev/null", finalize: true))
        enum Failure: Error { case callback }
        #expect(throws: Failure.callback) {
            try config.withOptionBuffer { _ in
                config.replace(with: replacement)
                #expect(original != nil)
                throw Failure.callback
            }
        }
        #expect(original == nil)
        let unloaded = TerminalRuntime.Config(handle: nil)
        #expect(unloaded.withOptionBuffer { _ in false } == nil)
    }

    @Test func concurrentReadersKeepThePublishedConfigurationThroughReplacement() async throws {
        var source = TerminalRuntime.ConfigHandle.load(
            data: Data("title = Published\nunknown-publication-key = true\n".utf8),
            source: URL(fileURLWithPath: "/test/published")
        )
        let active = TerminalRuntime.Config(handle: source)
        weak let retired = source?.storage
        let readers = try (0..<8).map { _ in
            let storage = try #require(source?.storage)
            return Task.detached { () -> Bool in
                // The test holds the main actor until it has replaced and released the source.
                await MainActor.run { #expect(active.title == "Replacement") }
                return withExtendedLifetime(storage) {
                    for _ in 0..<32 {
                        let view = storage.display
                        let metadata = storage.metadata
                        guard metadata.count == 1, let title = view.title, String(cString: title) == "Published",
                              String(cString: metadata.diagnostics.pointee.key) == "unknown-publication-key" else { return false }
                    }
                    return true
                }
            }
        }
        active.replace(with: try #require(TerminalRuntime.ConfigHandle.load(
            data: Data("title = Replacement\n".utf8), source: URL(fileURLWithPath: "/test/current")
        )))
        source = nil
        for reader in readers { #expect(await reader.value) }
        #expect(active.title == "Replacement")
        #expect(retired == nil)
    }

    @Test func sharedConfigRetainsItsHandleAndBindings() throws {
        var source: TemporaryConfig? = try TemporaryConfig("title = Original\nkeybind = clear\nkeybind = cmd+k=new_window")
        let clone = try #require(source?.frozen())
        #expect(clone.config === source?.config)
        try source?.reload("title = Replacement\nkeybind = clear\nkeybind = cmd+j=new_window")
        source = nil
        #expect(clone.snapshot.title == "Original")
        #expect(clone.keyboardShortcut(for: "new_window") == .init("k", modifiers: .command))
    }

    @Test func unloadedSnapshotPreservesFallbacks() {
        let config = TerminalRuntime.Config(handle: nil)
        let snapshot = config.snapshot
        #expect(!snapshot.loaded)
        #expect(snapshot.errors.isEmpty)
        #expect(snapshot.title == nil)
        #expect(snapshot.commandPaletteEntries.isEmpty)
        #expect(snapshot.backgroundOpacity == 1)
        #expect(snapshot.window.stepResize)
        #expect(snapshot.window.maximize)
        #expect(snapshot.shouldQuitAfterLastWindowClosed)
        #expect(snapshot.autoSecureInput)
        #expect(snapshot.secureInputIndication)
        #expect(snapshot.macosAppleScript)
        #expect(snapshot.resizeOverlayDuration == 1000)
        #expect(snapshot.notifyOnCommandFinishAfter == .seconds(5))
        #expect(snapshot.undoTimeout == .seconds(5))
        #expect(config.keyboardShortcut(for: "new_window") == nil)
    }

    @Test func scalarAndStringSnapshotValuesUseLoadedConfiguration() throws {
        let config = try TemporaryConfig("""
        title = 原生快照
        background-opacity = 0.6
        bell-audio-volume = 0.25
        initial-window = false
        quit-after-last-window-closed = false
        macos-auto-secure-input = false
        macos-secure-input-indication = false
        macos-applescript = false
        macos-shortcuts = deny
        macos-window-shadow = true
        quick-terminal-autohide = false
        quick-terminal-animation-duration = 0.4
        resize-overlay-duration = 2s
        notify-on-command-finish-after = 3s
        undo-timeout = 4s
        """)
        #expect(config.errors.isEmpty)
        let snapshot = config.snapshot
        #expect(snapshot.title == "原生快照")
        #expect(snapshot.backgroundOpacity == 0.6)
        #expect(snapshot.bellAudioVolume == 0.25)
        #expect(!snapshot.initialWindow)
        #expect(!snapshot.shouldQuitAfterLastWindowClosed)
        #expect(!snapshot.autoSecureInput)
        #expect(!snapshot.secureInputIndication)
        #expect(!snapshot.macosAppleScript)
        #expect(snapshot.macosShortcuts == .deny)
        #expect(snapshot.macosWindowShadow)
        #expect(!snapshot.quickTerminalAutoHide)
        #expect(snapshot.quickTerminalAnimationDuration == 0.4)
        #expect(snapshot.resizeOverlayDuration == 2000)
        #expect(snapshot.notifyOnCommandFinishAfter == .seconds(3))
        #expect(snapshot.undoTimeout == .seconds(4))
    }

    @Test func durationSnapshotRetainsMillisecondBoundsAndPrecision() throws {
        let config = try TemporaryConfig("""
        resize-overlay-duration = 1s750ms999us
        notify-on-command-finish-after = 600y
        undo-timeout = 1s0
        """)
        #expect(config.errors.isEmpty)
        #expect(config.snapshot.resizeOverlayDuration == 1750)
        #expect(config.snapshot.notifyOnCommandFinishAfter == .milliseconds(UInt32.max))
        #expect(config.snapshot.undoTimeout == .zero)
    }

    @Test func replacementInvalidatesObservationOnceForTheWholeGeneration() throws {
        let config = try TemporaryConfig("title = Before\nbackground-opacity = 0.3")
        let changes = Mutex(0)
        withObservationTracking {
            _ = config.snapshot.title
            _ = config.backgroundOpacity
            _ = config.window.titleFontFamily
        } onChange: {
            changes.withLock { $0 += 1 }
        }
        try config.reload("title = After\nbackground-opacity = 0.7\nwindow-title-font-family = After Font")
        #expect(changes.withLock { $0 } == 1)
        #expect(config.snapshot.title == "After")
        #expect(config.backgroundOpacity == 0.7)
        #expect(config.window.titleFontFamily == "After Font")
    }

    @Test func userConfigurationChangesApplyOnlyToRestartedApp() throws {
        let file = try TemporaryConfig("title = Before")
        let app = TerminalRuntime.App(configPath: file.temporaryFile.path)
        let other = TerminalRuntime.App(configPath: file.temporaryFile.path)
        try file.saveAppSettings(["title": "After"])
        app.applyTheme()
        #expect(app.config.snapshot.title == "Before")
        let restarted = TerminalRuntime.App(configPath: file.temporaryFile.path)
        #expect(restarted.config.snapshot.title == "After")
        #expect(other.config.snapshot.title == "Before")
    }
}
