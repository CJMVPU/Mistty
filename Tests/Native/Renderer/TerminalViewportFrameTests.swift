import AppKit
import Testing
@testable import Mistty

@Suite(.enabled(if: try MisttyGPUTestSupport.metal4Available(), "Requires a Metal 4 GPU"))
@MainActor
struct TerminalViewportFrameTests {
    @Test func heldRowsSurviveChangesUntilTheNextBoundaryAndRetireOnTheGPU() async throws {
        let config = try TemporaryConfig("cursor-effect = false\ncursor-style-blink = false\nshell-integration = none")
        let app = TerminalRuntime.App(configPath: config.temporaryFile.path)
        var base = TerminalRuntime.SurfaceConfiguration()
        let esc = "\u{1b}["
        let hold = "\(esc)?2026h", resume = "\(esc)?2026l"
        func emit(_ string: String) -> String { "printf %s \(Data(string.utf8).base64EncodedString()) | /usr/bin/base64 -D" }
        let original = "\(esc)2J\(esc)H\(esc)?25l\(esc)1;31mA字e\u{301}\(esc)0m\(esc)3;1Hstable"
        let first = "\(hold)\(esc)H\(esc)2KB\(esc)4;1Hpending"
        let second = "\(resume)\(hold)\(esc)HC\(esc)4;1Hchanged"
        base.command = "/bin/sh -c 'stty -echo; printf ready; read gate; \(emit(original)); read gate; \(emit(first)); " +
            "read gate; \(emit(second)); read gate; \(emit(resume + esc + "5;1Hdone")); exec /bin/cat'"
        let pane = TerminalRuntime.SurfaceView(app, baseConfig: base)
        defer { pane.releaseSession() }
        let surface = try #require(pane.surfaceModel)
        let presentation = surface.callbackContext.presentation
        let drawing = try #require(presentation.drawing)
        let channel = drawing.updates.channel
        surface.setSize(width: 640, height: 320)
        surface.setVisible(true)
        func wait(_ marker: String) async throws {
            try await NativeTestWait.until(marker, timeout: .seconds(5), polling: .milliseconds(5),
                diagnostics: { NativeTestWait.surfaceState(surface) }, {
                    presentation.current.width == 640 && channel.mailbox.pending == 0 &&
                    channel.read { channel.window.pointee.screen.width == 640 } &&
                    surface.readContents(viewport: false).contains(marker)
                })
        }
        try await wait("ready")
        let device = drawing.gpu.device
        let queue = try #require(device.makeMTL4CommandQueue())
        let format = try #require(surface.compositorInfo.pixelFormat)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: 640, height: 320, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        let rect = CGRect(x: 0, y: 0, width: 640, height: 320)
        func draw(_ marker: String, sequence: UInt64) async throws -> TerminalViewportFrame {
            #expect(surface.sendKeyEvent(.init(key: .enter, text: "\r")))
            try await wait(marker)
            drawing.updates.withUpdate(sequence: sequence) { drawing.updates.demand.request() }
            let result = surface.renderCompositor(texture: texture, queue: queue, rect: rect, clip: rect,
                                                  frame: .init(targetTime: CACurrentMediaTime(), sequence: sequence))
            try #require(result.contains(.composed) && !result.contains(.failed))
            presentation.waitForSubmissions()
            #expect(surface.renderRevision == sequence)
            #expect(presentation.residency.current == 0)
            return try #require(drawing.scene.lock.withLock { drawing.scene.displayed })
        }
        let initial = try await draw("stable", sequence: 1)
        let held = try await draw("pending", sequence: 2)
        let next = try await draw("changed", sequence: 3)
        let live = try await draw("done", sequence: 4)
        #expect(initial.rows[0] === held.rows[0])
        #expect(held.rows[0] !== next.rows[0])
        #expect(next.rows[2] === live.rows[2])
        #expect(ContentRow.scalar(held.rows[0].text.cells[0]) == 65)
        #expect(ContentRow.scalar(next.rows[0].text.cells[0]) == 66)
        #expect(ContentRow.scalar(live.rows[0].text.cells[0]) == 67)
        #expect(held.rows[0].styles != nil)
        #expect(held.rows[0].text.tails?[3].scalars?.pointee == 0x301)
    }
}
