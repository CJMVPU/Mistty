import AppKit
import Testing
@testable import Mistty

@MainActor struct SurfaceFaultTests {
    private func waitForFault(_ view: TerminalRuntime.SurfaceView, app: TerminalRuntime.App) async throws -> TerminalRuntime.SurfaceFault {
        let deadline = ContinuousClock.now + .seconds(5)
        while view.state.fault == nil && ContinuousClock.now < deadline {
            app.appTick()
            await Task.yield()
        }
        return try #require(view.state.fault)
    }

    @Test func failureKeepsItsCodeAcrossQueues() async {
        let failure = SessionFailure(errorCode: "OutOfMemory")
        let code = await Task.detached { failure.errorCode }.value
        #expect(code == "OutOfMemory")
        #expect(failure.kind == .ioFailed)
        #expect(SessionFailure(errorCode: "InputNotFound").kind == .inputFailed)
        #expect(SessionFailure(errorCode: "InputFailed").kind == .inputFailed)
        #expect(SessionFailure(errorCode: "OpenptyFailed").kind == .ptyUnavailable)
    }

    private func withFreshGrid(_ check: @escaping @MainActor (TerminalGrid) -> Void) {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        var checked = false
        app.onTerminalGridForTesting = { storage in
            storage.channel.read { check(storage.channel.grid) }
            checked = true
            storage.closeGrid()
        }
        var base = TerminalRuntime.SurfaceConfiguration()
        base.command = "/bin/cat"
        let view = TerminalRuntime.SurfaceView(app, baseConfig: base)
        #expect(checked && view.surfaceModel == nil)
    }

    @Test(arguments: ["OpenptyFailed", "InputNotFound", "OutOfMemory"])
    func fallbackClearsPreviousTextAndHidesCursor(code: String) {
        withFreshGrid { grid in
            for value in ["OLD CONTENT", code] {
                #expect(TerminalWriteFrame.notice(on: grid) { $0.fault(SessionFailure(errorCode: value)) })
            }
            let text = SurfaceTextRead(view: grid.textView()).snapshot(.viewport)?.text ?? ""
            #expect(!text.contains("OLD CONTENT"))
            #expect(text.contains(code) && text.contains("Close this terminal"))
            #expect(!grid.modes.pointee.enabled(.cursorVisible))
        }
    }

    @Test(arguments: [true, false])
    func noticePrintsLiteralCommandAndRestoresInputOnlyOnNormalExit(abnormal: Bool) {
        withFreshGrid { grid in
            grid.modes.pointee.set(.disableKeyboard, enabled: true)
            grid.activeStorage.keyboard.pointee.update(.replace, value: 1)
            let command = Array("echo 你好\n\u{1b}[2Jcontinued".utf8)
            let ok = command.withUnsafeBufferPointer { bytes in
                TerminalWriteFrame.notice(on: grid) { $0.exit(abnormal: abnormal, runtime: 250, command: bytes) }
            }
            #expect(ok)
            let text = SurfaceTextRead(view: grid.textView()).snapshot(.viewport)?.text ?? ""
            #expect(!text.contains("━"))
            #expect(text.contains("echo 你好") == abnormal)
            #expect(text.contains("[2Jcontinued") == abnormal)
            #expect(text.contains("Runtime: 250 ms") == abnormal)
            #expect(!grid.modes.pointee.enabled(.cursorVisible))
            #expect(grid.modes.pointee.enabled(.disableKeyboard) == abnormal)
            #expect(grid.activeStorage.keyboard.pointee.current == (abnormal ? 1 : 0))
        }
    }

    @Test func invalidExitCommandStopsBeforeRuntimeAndCursorChange() {
        withFreshGrid { grid in
            let ok = [UInt8.max].withUnsafeBufferPointer { bytes in
                TerminalWriteFrame.notice(on: grid) { $0.exit(abnormal: true, runtime: 250, command: bytes) }
            }
            #expect(!ok)
            let text = SurfaceTextRead(view: grid.textView()).snapshot(.viewport)?.text ?? ""
            #expect(text.contains("failed to launch"))
            #expect(!text.contains("Runtime:"))
            #expect(grid.modes.pointee.enabled(.cursorVisible))
        }
    }

    @Test(arguments: [false, true])
    func startupInputFailureReachesUnattachedNativeView(oversized: Bool) async throws {
        let input = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: input) }
        if oversized {
            #expect(FileManager.default.createFile(atPath: input.path, contents: nil))
            let file = try FileHandle(forWritingTo: input)
            try file.truncate(atOffset: 11 * 1024 * 1024)
            try file.close()
        }
        let config = try TemporaryConfig("input = path:\(input.path)")
        let app = TerminalRuntime.App(configPath: config.temporaryFile.path)
        var base = TerminalRuntime.SurfaceConfiguration()
        base.command = "/bin/cat"
        base.workingDirectory = FileManager.default.temporaryDirectory.path
        let view = TerminalRuntime.SurfaceView(app, baseConfig: base)
        #expect(view.window == nil)
        let surface = try #require(view.surfaceModel)
        let fault = try await waitForFault(view, app: app)
        #expect(fault.kind == .inputFailed)
        #expect(fault.errorCode == (oversized ? "InputFailed" : "InputNotFound"))
        #expect(view.state.childExitedMessage == nil)
        #expect(!surface.needsQuitConfirmation)
        // Exceed the 64-entry IO mailbox capacity. Failed startup still has to
        // dispose input and configuration messages without blocking the UI.
        for _ in 0..<200 { surface.sendText("input after failure") }
        surface.updateConfig(config)
        #expect(view.state.fault == fault)
        // Accepted native delivery must not write presentation prose into terminal contents.
        #expect(!surface.readContents(viewport: false).contains("Terminal IO failed"))
    }

    @Test func closingBeforeFaultDeliveryReleasesSurfaceAndApp() async throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let config = try TemporaryConfig("input = path:\(missing.path)")
        var app: TerminalRuntime.App? = TerminalRuntime.App(configPath: config.temporaryFile.path)
        weak let weakApp = app
        var base = TerminalRuntime.SurfaceConfiguration()
        base.command = "/bin/cat"
        var view: TerminalRuntime.SurfaceView? = TerminalRuntime.SurfaceView(try #require(app), baseConfig: base)
        weak let weakView = view
        #expect(view?.surfaceModel != nil)
        view = nil
        app = nil
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(weakView == nil)
        #expect(weakApp == nil)
    }
}
