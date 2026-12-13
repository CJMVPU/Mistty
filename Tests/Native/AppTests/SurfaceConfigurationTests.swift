import AppKit
import Testing
@testable import Mistty

@Suite(.serialized)
@MainActor struct SurfaceConfigurationTests {
    @Test func inheritedValuesRemainOwnedAfterCoreRelease() async throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        var base = TerminalRuntime.SurfaceConfiguration()
        base.command = "/bin/cat"
        base.workingDirectory = FileManager.default.temporaryDirectory.path
        base.fontSize = 17
        var view: TerminalRuntime.SurfaceView? = TerminalRuntime.SurfaceView(app, baseConfig: base)
        let configs = try [SurfaceContext.window, SurfaceContext.tab, SurfaceContext.split].map { context in
            let surface = try #require(view?.surfaceModel)
            return TerminalRuntime.SurfaceConfiguration(inheriting: surface, context: context,
                                                policy: app.config.snapshot.inheritance)
        }
        let source = Weak(view?.surfaceModel)
        view = nil
        try await NativeTestWait.until("source surface released", timeout: .seconds(3), polling: .milliseconds(10),
                                      diagnostics: { "retained=\(source.value != nil)" }, {
            source.value == nil
        })
        for (config, context) in zip(configs, [SurfaceContext.window, SurfaceContext.tab, SurfaceContext.split]) {
            #expect(config.workingDirectory == base.workingDirectory)
            #expect(config.fontSize == 17)
            #expect(config.context == context)
            #expect(config.command == nil && config.environmentVariables.isEmpty)
        }
    }

    @Test func inheritedConfigurationRespectsDisabledValues() throws {
        let config = try TemporaryConfig("""
        window-inherit-font-size = false
        window-inherit-working-directory = false
        tab-inherit-working-directory = false
        split-inherit-working-directory = false
        """)
        let app = TerminalRuntime.App(configPath: config.temporaryFile.path)
        var base = TerminalRuntime.SurfaceConfiguration()
        base.command = "/bin/cat"
        base.workingDirectory = FileManager.default.temporaryDirectory.path
        let view = TerminalRuntime.SurfaceView(app, baseConfig: base)
        let surface = try #require(view.surfaceModel)
        for context in [SurfaceContext.window, SurfaceContext.tab, SurfaceContext.split] {
            let inherited = TerminalRuntime.SurfaceConfiguration(inheriting: surface, context: context, policy: app.config.snapshot.inheritance)
            #expect(inherited.workingDirectory == nil)
            #expect(inherited.fontSize == 0)
            #expect(inherited.context == context)
        }
    }
}
