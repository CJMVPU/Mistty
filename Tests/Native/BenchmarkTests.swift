import Foundation
import Testing
@testable import Mistty

extension Tag {
    @Tag static var benchmark: Self
}

/// Profile this test in Instruments to include the application's real PTY
/// reader, Swift parser and page storage. The child waits until setup is done.
@Suite("Benchmarks", .tags(.benchmark))
@MainActor struct BenchmarkTests {
    @Test func nativeTerminalStream() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let rows = (0..<1200).map { "row-\($0) 终端 e\u{301}" }
        let source = rows.map { "\u{1b}[32m\($0)\u{1b}[0m\r\n" }.joined()
            + "\u{1b}[?1049hdiscard-on-return\u{1b}[?1049lstream-complete"
        try Data(source.utf8).write(to: directory.appendingPathComponent("stream.vt"))

        let app = TerminalRuntime.App(configPath: "/dev/null")
        var config = TerminalRuntime.SurfaceConfiguration()
        config.workingDirectory = directory.path
        config.command = #"/bin/sh -c 'stty raw -echo; printf stream-ready; dd bs=1 count=1 >/dev/null 2>&1; printf "\r\033[2K"; /bin/cat stream.vt; exec /bin/cat'"#
        let view = TerminalRuntime.SurfaceView(app, baseConfig: config)
        defer { view.releaseSession() }
        let surface = try #require(view.surfaceModel)
        func waitForMarker(_ text: String) async throws {
            try await NativeTestWait.until("terminal stream \(text)", timeout: .seconds(8), polling: .milliseconds(10),
                diagnostics: { NativeTestWait.surfaceState(surface, expectedText: text) },
                { surface.readContents(viewport: true).contains(text) })
        }
        try await waitForMarker("stream-ready")
        let start = ContinuousClock.now
        surface.sendText("x")
        try await waitForMarker("stream-complete")
        let elapsed = ContinuousClock.now - start
        let text = surface.readContents(viewport: false)
        let actual = text.split(separator: "\n").filter { $0.hasPrefix("row-") }
        #expect(actual.count == rows.count)
        #expect(actual.elementsEqual(rows, by: { $0 == $1 }))
        #expect(!text.contains("discard-on-return"))
        print("Native terminal stream bytes=\(source.utf8.count) rows=\(actual.count) elapsed=\(elapsed)")
    }
}
