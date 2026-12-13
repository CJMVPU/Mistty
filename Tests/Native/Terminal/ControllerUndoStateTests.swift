import AppKit
import Testing
@testable import Mistty

@MainActor struct ControllerUndoStateTests {
    @Test func tabMotionClampsEvenAtIntegerLimits() {
        typealias Tab = TerminalRuntime.TabDestination
        #expect(Tab.movedIndex(from: 2, by: .min, count: 5) == 0)
        #expect(Tab.movedIndex(from: 2, by: -1, count: 5) == 1)
        #expect(Tab.movedIndex(from: 2, by: 0, count: 5) == 2)
        #expect(Tab.movedIndex(from: 2, by: 1, count: 5) == 3)
        #expect(Tab.movedIndex(from: 2, by: .max, count: 5) == 4)
    }

    @Test func titleBindingsKeepWindowAndSurfaceNamesIndependent() throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        var config = TerminalRuntime.SurfaceConfiguration()
        config.command = "/bin/cat"
        let controller = TerminalController(app, withBaseConfig: config)
        defer { app.windowRegistry.all.forEach { $0.window?.close() } }
        _ = try #require(controller.window)
        let view = try #require(controller.surfaceTree.first)
        let surface = try #require(view.surfaceModel)
        #expect(surface.perform(action: "set_surface_title:终端🙂"))
        #expect(surface.callbackContext.titleStorage == Data("终端🙂".utf8))
        for action in ["set_tab_title", "set_window_title"] {
            #expect(surface.perform(action: "\(action):工作区🙂"))
            #expect(controller.titleOverride == "工作区🙂")
            #expect(surface.callbackContext.titleStorage == Data("终端🙂".utf8))
            #expect(surface.perform(action: "\(action):"))
            #expect(controller.titleOverride == nil)
        }
        #expect(!surface.perform(action: "show_on_screen_keyboard"))
    }

    @Test func closeUndoPreservesTitleOpacityAndNonrestorableCommandWindow() throws {
        let config = try TemporaryConfig("confirm-close-surface = false\nundo-timeout = 30s\nbackground-opacity = 0.7")
        let app = TerminalRuntime.App(configPath: config.temporaryFile.path)
        var surfaceConfig = TerminalRuntime.SurfaceConfiguration()
        surfaceConfig.command = "/bin/zsh -f"
        surfaceConfig.workingDirectory = FileManager.default.temporaryDirectory.path
        let controller = TerminalController(app, withBaseConfig: surfaceConfig)
        let window = try #require(controller.window)
        let surface = try #require(controller.surfaceTree.first)
        controller.titleOverride = "Saved command tab"
        controller.isBackgroundOpaque = true
        controller.syncAppearance()
        #expect(!window.isRestorable)
        let undo = app.undoManager
        undo.groupsByEvent = false
        defer { undo.removeAllActions(); app.windowRegistry.all.forEach { $0.window?.close() } }
        undo.beginUndoGrouping()
        controller.closeWindowImmediately()
        undo.endUndoGrouping()
        for _ in 0..<2 {
            undo.undo()
            let restored = try #require(app.windowRegistry.owner(of: surface) as? TerminalController)
            let restoredWindow = try #require(restored.window)
            #expect(restored.titleOverride == "Saved command tab")
            #expect(restored.isBackgroundOpaque)
            #expect(restoredWindow.title == "Saved command tab")
            #expect(!restoredWindow.isRestorable)
            undo.redo()
        }
    }
}
