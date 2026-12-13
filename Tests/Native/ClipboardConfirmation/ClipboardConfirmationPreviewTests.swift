import AppKit
import Testing
@testable import Mistty

@MainActor struct ClipboardConfirmationPreviewTests {
    @Test func mixedTextAndPNGShowsBothRepresentations() throws {
        let png = try pngData()
        let preview = ClipboardConfirmationPreview(contents: [
            .init(mime: "text/plain", data: Data("private text".utf8)),
            .init(mime: "image/png", data: png),
        ])
        #expect(preview.items.map(\.mime) == ["text/plain", "image/png"])
        #expect(preview.items.first?.text == "private text")
        #expect(preview.items.last?.image != nil)
        #expect(preview.items.map(\.byteCount) == [12, png.count])
    }

    @Test func textAndBinaryShowsAllMIMESummaries() {
        let preview = ClipboardConfirmationPreview(contents: [
            .init(mime: "text/plain", data: Data("text".utf8)),
            .init(mime: "application/octet-stream", data: Data([0, 255, 1])),
        ])
        #expect(preview.items.map(\.summary) == [
            "text/plain (4 bytes)", "application/octet-stream (3 bytes)",
        ])
        #expect(preview.items.first?.text == "text")
    }

    @Test func availableMIMEsAreDisclosedWithoutReadingTheirData() {
        let preview = ClipboardConfirmationPreview(contents: [], availableMimes: ["text/plain", "image/png"])
        #expect(preview.items.isEmpty)
        #expect(preview.availableMimes == ["text/plain", "image/png"])
    }

    @Test func invalidTextAndImageRemainVisibleAsByteSummaries() {
        let preview = ClipboardConfirmationPreview(contents: [
            .init(mime: "text/plain", data: Data([255])),
            .init(mime: "image/png", data: Data([0])),
        ])
        #expect(preview.items.map(\.summary) == ["text/plain (1 bytes)", "image/png (1 bytes)"])
        #expect(preview.items.allSatisfy { $0.text == nil && $0.image == nil })
    }

    @Test func closingConfirmationWindowDeniesCurrentRequestOnce() throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        var configuration = TerminalRuntime.SurfaceConfiguration()
        configuration.command = "/bin/cat"
        configuration.workingDirectory = FileManager.default.temporaryDirectory.path
        let surface = TerminalRuntime.SurfaceView(app, baseConfig: configuration)
        let delegate = ConfirmationDelegate()
        var results: [Bool] = []
        let request = TerminalRuntime.ClipboardConfirmationRequest(
            surface: surface, contents: "private text", kind: .kitty_read
        ) { _, confirmed, _ in results.append(confirmed) }
        let controller = ClipboardConfirmationController(confirmation: request, delegate: delegate)
        let window = try #require(controller.window)
        window.close()
        #expect(results == [false])
        request.cancel()
        request.complete()
        #expect(results == [false])
        withExtendedLifetime(app) {}
    }

    @Test func completedRequestWindowCloseDoesNotDenyOrCompleteAgain() throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        let surface = makeSurface(app)
        let delegate = ConfirmationDelegate()
        var results: [Bool] = []
        var remembered: [Bool] = []
        let request = TerminalRuntime.ClipboardConfirmationRequest(
            surface: surface, contents: "approved text", kind: .kitty_read
        ) { _, confirmed, remember in
            results.append(confirmed)
            remembered.append(remember)
        }
        let controller = ClipboardConfirmationController(confirmation: request, delegate: delegate)
        let window = try #require(controller.window)
        request.complete(remember: true)
        window.close()
        request.complete()
        request.cancel()
        #expect(results == [true])
        #expect(remembered == [true])
        #expect(delegate.cancellations == 0)
        withExtendedLifetime(app) {}
    }

    @Test func clipboardProtocolConfirmationRetainsSnapshotAndRejectsStaleApproval() throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        let surface = makeSurface(app)
        let context = try #require(surface.surfaceModel).callbackContext
        context.status.pointee.policy.clipboard_write = SelectionAccess.ask.rawValue
        var text = Data("old".utf8)
        var binary = Data([0, 255])
        let password = Data("secret".utf8)
        let upload = KittyClipboard(operation: .write([.init(mime: "text/plain", data: text),
                                                       .init(mime: "application/octet-stream", data: binary)]),
                                    id: "1", primary: false, password: password, name: "test", bell: true,
                                    grant: context.clipboardGrants.check(password, writing: true))
        TerminalRuntime.App.handleClipboard(upload, context: context)
        text[0] = 110
        binary[0] = 42
        let request = try #require(surface.pendingClipboardConfirmation)
        #expect(request.preview.items.map(\.summary) == ["text/plain (3 bytes)", "application/octet-stream (2 bytes)"])
        #expect(request.preview.items.first?.text == "old")
        #expect(request.canRemember)
        context.clipboardGrants.reset()
        request.complete(remember: true)
        request.cancel()
        #expect(!request.isPending)
        #expect(!context.clipboardGrants.check(password, writing: true).granted)
        withExtendedLifetime(app) {}
    }

    @Test func clipboardProtocolProtectsMultilinePasteUntilConfirmation() throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        let view = makeSurface(app)
        let surface = try #require(view.surfaceModel)
        let text = "first\nsecond"
        #expect(surface.pasteClipboard(Data(text.utf8)))
        let request = try #require(view.pendingClipboardConfirmation)
        #expect(request.contents == text)
        request.cancel()
        request.complete()
        #expect(!request.isPending)
        withExtendedLifetime(app) {}
    }

    @Test func allTextRepresentationsArePreviewedAsLiteralText() {
        let preview = ClipboardConfirmationPreview(contents: [
            .init(mime: "text/plain", data: Data("plain".utf8)),
            .init(mime: "text/html", data: Data("<b>rich</b>".utf8)),
        ])
        #expect(preview.items.map(\.text) == ["plain", "<b>rich</b>"])
    }

    private func makeSurface(_ app: TerminalRuntime.App) -> TerminalRuntime.SurfaceView {
        var configuration = TerminalRuntime.SurfaceConfiguration()
        configuration.command = "/bin/cat"
        configuration.workingDirectory = FileManager.default.temporaryDirectory.path
        return TerminalRuntime.SurfaceView(app, baseConfig: configuration)
    }

    private func pngData() throws -> Data {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 4, bitsPerPixel: 32))
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }
}

@MainActor private final class ConfirmationDelegate: ClipboardConfirmationViewDelegate {
    private(set) var cancellations = 0

    func clipboardConfirmationComplete(_ action: ClipboardConfirmationView.Action, remember: Bool) {
        if action == .cancel { cancellations += 1 }
    }
}
