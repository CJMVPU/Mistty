import AppKit
import SwiftUI
import Testing
@testable import Mistty

@Suite(.serialized)
@MainActor struct SurfaceDisplayConfigTests {
    private func makeView(_ app: TerminalRuntime.App) -> TerminalRuntime.SurfaceView {
        var config = TerminalRuntime.SurfaceConfiguration()
        config.command = "/bin/cat"
        config.workingDirectory = FileManager.default.temporaryDirectory.path
        return TerminalRuntime.SurfaceView(app, baseConfig: config)
    }

    private func deliver(_ config: TemporaryConfig, to view: TerminalRuntime.SurfaceView) throws {
        let surface = try #require(view.surfaceModel)
        #expect(surface.updateConfig(config))
    }

    private func drainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    @Test func appConfigurationFanoutUpdatesEachSurfaceAndTheAppProjection() async throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        let first = makeView(app)
        let second = makeView(app)
        var source: TemporaryConfig? = try TemporaryConfig("background-opacity = 0.35\nscrollbar = never")
        weak let releasedSource = source
        app.updateConfig(try #require(source))
        source = nil
        #expect(releasedSource == nil)
        await drainQueue()
        #expect(first.derivedConfig.backgroundOpacity == 0.35)
        #expect(second.derivedConfig.backgroundOpacity == 0.35)
        #expect(first.derivedConfig.scrollbar == .never && second.derivedConfig.scrollbar == .never)
        #expect(app.config.snapshot.backgroundOpacity == 0.35)
    }

    @Test func configuredFontAdjustmentsReachTheCellGridAndResetOnReload() throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        let view = makeView(app)
        let surface = try #require(view.surfaceModel)
        let baseline = surface.callbackContext.status.pointee.layout.geometry.cell
        #expect(baseline.width > 0 && baseline.height > 0)
        let changes = try TemporaryConfig("adjust-cell-width = 7\nadjust-cell-height = 100%")
        try deliver(changes, to: view)
        let changed = surface.callbackContext.status.pointee.layout.geometry.cell
        #expect(changed.width == baseline.width + 7)
        #expect(changed.height == baseline.height * 2)
        try deliver(try TemporaryConfig("adjust-cell-width =\nadjust-cell-height ="), to: view)
        let reset = surface.callbackContext.status.pointee.layout.geometry.cell
        #expect(reset.width == baseline.width && reset.height == baseline.height)
    }

    @Test func appAppearanceReplaysThePublishedGenerationWithoutMutatingItsSource() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let light = directory.appendingPathComponent("Light")
        let dark = directory.appendingPathComponent("Dark")
        try "background = #123456".write(to: light, atomically: true, encoding: .utf8)
        try "background = #654321".write(to: dark, atomically: true, encoding: .utf8)
        let source = try TemporaryConfig("theme = light:\(light.path),dark:\(dark.path)")
        let app = TerminalRuntime.App(configPath: "/dev/null")
        app.updateConfig(source)
        let initial = app.config
        app.setColorScheme(dark: true)
        #expect(app.config.config !== initial.config)
        #expect(app.config.snapshot.backgroundColor == Color(red: 0x65 / 255.0, green: 0x43 / 255.0, blue: 0x21 / 255.0))
        #expect(source.snapshot.backgroundColor == Color(red: 0x12 / 255.0, green: 0x34 / 255.0, blue: 0x56 / 255.0))
        app.setColorScheme(dark: false)
        #expect(app.config.snapshot.backgroundColor == initial.snapshot.backgroundColor)
    }

    @Test func retiredSessionIDCannotReachAReplacementDuringMessageDelivery() throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        let original = makeView(app)
        weak let live = original.surfaceModel
        let originalID = try #require(live?.callbackContext.status.pointee.session_id)
        #expect(originalID != 0)
        #expect(live?.callbackContext.status.pointee.initial_session == true)
        var replacement: TerminalRuntime.SurfaceView?
        let found = app.withSession(originalID) { borrowed in
            original.releaseSession()
            replacement = makeView(app)
            #expect(borrowed === live)
            #expect(borrowed.callbackContext.status.pointee.session_id == originalID)
        }
        #expect(found)
        #expect(live == nil)
        var staleDeliveries = 0
        let resolved = app.withSession(originalID) { _ in staleDeliveries += 1 }
        #expect(!resolved && staleDeliveries == 0)
        let next = try #require(replacement?.surfaceModel)
        #expect(next.callbackContext.status.pointee.session_id != originalID)
        #expect(!next.callbackContext.status.pointee.initial_session)
        withExtendedLifetime(replacement) {}
    }

    @Test func broadcastSkipsRemovedSessionsAndDefersNewRegistrationsAfterFailure() throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        let first = makeView(app)
        let removed = makeView(app)
        let middle = makeView(app)
        let last = makeView(app)
        var added: TerminalRuntime.SurfaceView?
        let original = try [first, removed, middle, last].map { view in
            ObjectIdentifier(try #require(view.surfaceModel).callbackContext)
        }
        var visited: [ObjectIdentifier] = []
        app.visitSessions { session in
            visited.append(ObjectIdentifier(session.callbackContext))
            guard session === first.surfaceModel else { return true }
            removed.releaseSession()
            added = makeView(app)
            return false
        }
        #expect(visited == [original[0], original[2], original[3]])
        let addedID = ObjectIdentifier(try #require(added?.surfaceModel).callbackContext)
        visited.removeAll()
        app.visitSessions { visited.append(ObjectIdentifier($0.callbackContext)); return true }
        #expect(visited == [original[0], original[3], original[2], addedID])
        withExtendedLifetime((first, middle, last, added)) {}
    }

    @Test func surfaceUpdateCopiesDisplayValuesWithoutCreatingAnotherParser() async throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        let view = makeView(app)
        let other = makeView(app)
        let appConfig = app.config
        let originalOther = other.derivedConfig
        var source: TemporaryConfig? = try TemporaryConfig("""
        background = #123456
        background-opacity = 0.4
        background-blur = 12
        macos-window-shadow = false
        window-title-font-family = 借用字体 Display Font
        window-theme = light
        scrollbar = never
        """)
        #expect(source?.errors.isEmpty == true)
        let handles = TerminalRuntime.ConfigHandle.constructedHandlesForTesting
        try deliver(try #require(source), to: view)
        #expect(TerminalRuntime.ConfigHandle.constructedHandlesForTesting == handles)
        // Publication stays deferred, but all borrowed values must already be owned.
        #expect(view.derivedConfig.windowTitleFontFamily == nil)
        try source?.reload("window-title-font-family = Replacement Font\nbackground = #ffffff")
        source = nil
        await drainQueue()

        #expect(view.derivedConfig.backgroundColor == Color(red: 0x12 / 255.0, green: 0x34 / 255.0, blue: 0x56 / 255.0))
        #expect(view.derivedConfig.backgroundOpacity == 0.4)
        #expect(view.derivedConfig.backgroundBlur == .radius(12))
        #expect(!view.derivedConfig.macosWindowShadow)
        #expect(view.derivedConfig.windowTitleFontFamily == "借用字体 Display Font")
        #expect(view.derivedConfig.windowAppearance?.name == .aqua)
        #expect(view.derivedConfig.scrollbar == .never)
        #expect(app.config === appConfig)
        #expect(other.derivedConfig.backgroundColor == originalOther.backgroundColor)
        #expect(other.derivedConfig.backgroundOpacity == originalOther.backgroundOpacity)
        #expect(other.derivedConfig.windowTitleFontFamily == originalOther.windowTitleFontFamily)
    }

    @Test(arguments: [
        "",
        "window-theme = light\nbackground = #000000",
        "window-theme = dark\nbackground = #ffffff",
        "window-theme = auto\nbackground = #ffffff",
        "window-theme = auto\nbackground = #000000",
    ])
    func surfaceDisplayMatchesFullSnapshot(_ settings: String) async throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        let view = makeView(app)
        let source = try TemporaryConfig(settings)
        #expect(source.errors.isEmpty)
        let expected = TerminalRuntime.SurfaceView.DerivedConfig(source.snapshot)
        try deliver(source, to: view)
        await drainQueue()
        let actual = view.derivedConfig
        #expect(actual.backgroundColor == expected.backgroundColor)
        #expect(actual.backgroundOpacity == expected.backgroundOpacity)
        #expect(actual.backgroundBlur == expected.backgroundBlur)
        #expect(actual.macosWindowShadow == expected.macosWindowShadow)
        #expect(actual.windowTitleFontFamily == expected.windowTitleFontFamily)
        #expect(actual.windowAppearance?.name == expected.windowAppearance?.name)
        #expect(actual.scrollbar == expected.scrollbar)
    }

    @Test(arguments: [false, true])
    func paneDispatchesNamedTableSequenceAndItsChainedAction(usingLegacyAndW3CNames: Bool) async throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        let view = makeView(app)
        let surface = try #require(view.surfaceModel)
        try deliver(try TemporaryConfig("""
        keybind = clear
        keybind = f6=activate_key_table:modal
        keybind = modal/\(usingLegacyAndW3CNames ? "KeyA>physical:up" : "f7>f8")=toggle_readonly
        keybind = chain=set_surface_title:Named table chain
        """), to: view)
        #expect(surface.sendKeyEvent(.init(key: .f6)))
        #expect(surface.sendKeyEvent(.init(key: usingLegacyAndW3CNames ? .a : .f7)))
        #expect(surface.sendKeyEvent(.init(key: usingLegacyAndW3CNames ? .arrowUp : .f8)))
        let deadline = ContinuousClock.now + .seconds(3)
        while (!view.readonly || view.title != "Named table chain") && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(view.readonly)
        #expect(view.title == "Named table chain")
    }

    @Test(arguments: [false, true])
    func surfaceDisplayPreservesOnlyMatchingOSC11Background(_ matching: Bool) async throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        let view = makeView(app)
        view.acceptColorChange(.init(c: .init(kind: ActionColorKind.background,
                                             r: 0x12, g: 0x34, b: 0x56)))
        await drainQueue()
        let cached = try #require(view.backgroundColor)
        let source = try TemporaryConfig("background = \(matching ? "#123456" : "#ffffff")")
        try deliver(source, to: view)
        await drainQueue()
        #expect(view.backgroundColor == (matching ? cached : nil))
    }

    @Test func unloadedDisplayPreservesFullSnapshotFallbacks() {
        let display = TerminalRuntime.SurfaceView.DerivedConfig(TerminalRuntime.Config(handle: nil).snapshot)
        #expect(display.backgroundColor == Color(NSColor.windowBackgroundColor))
        #expect(display.backgroundOpacity == 1)
        #expect(display.backgroundBlur == .disabled)
        #expect(!display.macosWindowShadow)
        #expect(display.windowTitleFontFamily == nil)
        #expect(display.windowAppearance == nil)
        #expect(display.scrollbar == .system)
    }

    @Test(arguments: [false, true])
    func globalKeyChainKeepsItsOperandsAcrossReentrantConfigurationAndSessionReplacement(fromSurface: Bool) async throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        let first = makeView(app)
        let removed = makeView(app)
        var added: TerminalRuntime.SurfaceView?
        let replacement = try TemporaryConfig("keybind = clear\ntitle = Replacement")
        let marker = "Original chain " + String(repeating: "🙂", count: 20)
        app.updateConfig(try TemporaryConfig("""
        keybind = clear
        keybind = global:f8=undo
        keybind = chain=set_surface_title:\(marker)
        """))
        app.undoManager.beginUndoGrouping()
        app.undoManager.registerUndo(withTarget: app) { owner in
            MainActor.assumeIsolated {
                owner.updateConfig(replacement)
                removed.releaseSession()
                added = makeView(owner)
            }
        }
        app.undoManager.endUndoGrouping()
        let key = TerminalRuntime.Input.KeyEvent(key: .f8)
        let consumed = fromSurface ? try #require(first.surfaceModel).sendKeyEvent(key) : app.sendKeyEvent(key)
        #expect(consumed)
        #expect(app.config.title == "Replacement")
        #expect(removed.surfaceModel == nil)
        let deadline = ContinuousClock.now + .seconds(3)
        while (first.title != marker || added?.title != marker) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(first.title == marker && added?.title == marker)
        #expect(!app.sendKeyEvent(.init(key: .f8)))
    }

    @Test func appPublicationOwnsCompleteConfigAndBindings() throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        var source: TemporaryConfig? = try TemporaryConfig("""
        title = App callback title
        keybind = clear
        keybind = cmd+k=new_window
        """)
        let borrowed = try #require(source?.config)
        let handles = TerminalRuntime.ConfigHandle.constructedHandlesForTesting
        app.updateConfig(try #require(source))
        #expect(TerminalRuntime.ConfigHandle.constructedHandlesForTesting == handles)
        #expect(app.config.config === borrowed)
        source = nil
        #expect(app.config.snapshot.title == "App callback title")
        #expect(app.config.keyboardShortcut(for: "new_window") == .init("k", modifiers: .command))
    }
}
