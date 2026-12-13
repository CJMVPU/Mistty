import AppKit
import Testing
@testable import Mistty

@Suite(.enabled(if: try MisttyGPUTestSupport.metal4Available(), "Requires a Metal 4 GPU"))
@MainActor
struct TerminalPaneImageTests {
    // The offscreen renderer returns premultiplied BGRA8 in Display P3.
    // Inspect those bytes before AppKit converts them to the display profile.
    private func pixels(_ image: CGImage) throws -> Data {
        try #require(image.width == 640 && image.height == 320)
        try #require(image.bitsPerPixel == 32 && image.bytesPerRow == 640 * 4)
        return try #require(image.dataProvider?.data) as Data
    }

    private final class FixtureBundle {}

    @Test func wallpaperDecodesBothCodecsAndRejectsBrokenOrOversizedInput() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1,
            bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 3, bitsPerPixel: 24))
        for (format, suffix) in [(NSBitmapImageRep.FileType.png, "png"), (.jpeg, "jpg")] {
            let bundle = Bundle(for: FixtureBundle.self)
            let huge = try #require(bundle.url(forResource: "oversized-\(suffix)", withExtension: "bin"))
            let wallpaper = TerminalWallpaper()
            wallpaper.configure(.init(path: huge.path))
            let rejected = try #require(wallpaper.prepare(device: device))
            #expect(rejected.texture == nil)
            for value: UInt8 in [0, 255] {
                let pixel = try #require(bitmap.bitmapData)
                for index in 0..<3 { pixel[index] = value }
                let data = try #require(bitmap.representation(using: format, properties: [:]))
                let file = folder.appendingPathComponent("\(value).\(suffix)")
                try data.write(to: file)
                wallpaper.configure(.init(path: file.path))
                let accepted = try #require(wallpaper.prepare(device: device))
                let texture = try #require(accepted.texture)
                try #require(texture.width == 1 && texture.height == 1)
                var rgba = [UInt8](repeating: 0, count: 4)
                texture.getBytes(&rgba, bytesPerRow: 4, from: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0)
                #expect(rgba == [value, value, value, 255])
                let truncated = folder.appendingPathComponent("short-\(value).\(suffix)")
                try data.prefix(12).write(to: truncated)
                wallpaper.configure(.init(path: truncated.path))
                let failed = try #require(wallpaper.prepare(device: device))
                #expect(failed.texture === texture)
            }
        }
    }

    @Test func offscreenKittyFramesShareTexturesAndRetireDeletedImages() async throws {
        let config = try TemporaryConfig("cursor-effect = false\ncursor-style-blink = false\nshell-integration = none")
        let app = TerminalRuntime.App(configPath: config.temporaryFile.path)
        var base = TerminalRuntime.SurfaceConfiguration()
        let escape = "\u{1b}"
        let data = "\(escape)[?2026h\(escape)[2J\(escape)[H\(escape)[?25l" +
            "\(escape)[48;2;0;0;255m\(escape)[2K\(escape)[2;1H\(escape)[2K\(escape)[0m" +
            "\(escape)[H\(escape)_Ga=T,f=32,s=1,v=1,i=1,q=2,z=1,c=4,r=2;/wAA/w==\(escape)\\" +
            "\(escape)[1;8H\(escape)_Ga=p,i=1,p=2,q=2,z=-1,c=4,r=2\(escape)\\" +
            "\(escape)[1;15H\(escape)_Ga=p,i=1,p=3,q=2,z=-2147483648,c=4,r=2\(escape)\\" +
            "\(escape)[4;1Himage-ready\(escape)[?2026l\(escape)[?2026h\(escape)[?2026l"
        let clear = "\(escape)[?2026h\(escape)_Ga=d,d=A,q=2\(escape)\\\(escape)[5;1Himage-gone\(escape)[?2026l\(escape)[?2026h\(escape)[?2026l"
        func emit(_ string: String) -> String { "printf %s \(Data(string.utf8).base64EncodedString()) | /usr/bin/base64 -D" }
        base.command = "/bin/sh -c 'stty -echo; printf waiting; read gate; \(emit(data)); read gate; \(emit(clear)); exec /bin/cat'"
        let pane = TerminalRuntime.SurfaceView(app, baseConfig: base)
        defer { pane.releaseSession() }
        let surface = try #require(pane.surfaceModel)
        let drawing = try #require(surface.callbackContext.presentation.drawing)
        surface.setSize(width: 640, height: 320)
        surface.setVisible(true)
        func wait(_ marker: String) async throws {
            try await NativeTestWait.until(marker, timeout: .seconds(5), polling: .milliseconds(5),
                diagnostics: { NativeTestWait.surfaceState(surface) }, {
                    drawing.updates.channel.read {
                        let size = drawing.updates.channel.window.pointee.screen
                        return size.width == 640 && size.height == 320
                    } && surface.readContents(viewport: false).contains(marker) &&
                    surface.callbackContext.presentation.current.width == 640 && drawing.updates.channel.mailbox.pending == 0
                })
        }
        func capture() throws -> CGImage {
            var prepared = false
            drawing.updates.withUpdate(sequence: 0) { prepared = drawing.updates.prepare() }
            #expect(prepared)
            return try #require(surface.copySnapshot())
        }
        try await wait("waiting")
        _ = try capture()
        #expect(surface.sendKeyEvent(.init(key: .enter, text: "\r")))
        try await wait("image-ready")
        for _ in 0..<4 {
            let data = try pixels(capture())
            let bands = data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> [Int] in
                let pixels = raw.bindMemory(to: UInt32.self)
                var starts: [Int] = []
                var previous = -2
                for x in 0..<640 {
                    for y in 0..<320 {
                        let value = pixels[y * 640 + x]
                        guard value >> 16 & 255 > 204, value >> 8 & 255 < 51, value & 255 < 51 else { continue }
                        if previous != x - 1 { starts.append(x) }
                        previous = x
                        break
                    }
                }
                return starts
            }
            #expect(bands.count == 2, "Visible red band starts \(bands)")
        }
        let sample = surface.rendererResources()
        #expect(sample.gpuImageTextureCount == 1)
        #expect(sample.gpuImageTexelBytes == 4)
        #expect(sample.cpuImagePendingBytes == 0)
        #expect(surface.imageResources().captureCacheReferenceBytes == 4)
        #expect(surface.sendKeyEvent(.init(key: .enter, text: "\r")))
        try await wait("image-gone")
        _ = try capture()
        #expect(surface.rendererResources().gpuImageTextureCount == 0)
        #expect(surface.imageResources().captureCacheReferenceBytes == 0)
        #expect(surface.imageResources().storagePixelBytes == 0)
    }

    @Test func offscreenWallpaperRetriesBrokenFilesAndUnloads() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = directory.appendingPathComponent("first.png")
        let second = directory.appendingPathComponent("second.jpg")
        func write(_ rgb: [UInt8], type: NSBitmapImageRep.FileType, to url: URL) throws {
            let channels = type == .png ? 4 : 3
            let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8,
                samplesPerPixel: channels, hasAlpha: channels == 4, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: channels * 2, bitsPerPixel: channels * 8))
            let bytes = try #require(bitmap.bitmapData)
            for pixel in 0..<4 {
                for i in 0..<channels { bytes[pixel * channels + i] = i == 3 ? 255 : rgb[i] }
            }
            try #require(bitmap.representation(using: type, properties: [:])).write(to: url)
        }
        try write([255, 0, 0], type: .png, to: first)
        try Data([255, 216, 0]).write(to: second)
        let settings = "cursor-style-blink = false\nshell-integration = none\nbackground-image-fit = stretch\nbackground-image-opacity = 1"
        let config = try TemporaryConfig(settings + "\nbackground-image = \(first.path)")
        let app = TerminalRuntime.App(configPath: config.temporaryFile.path)
        var base = TerminalRuntime.SurfaceConfiguration()
        base.command = "/bin/cat"
        let pane = TerminalRuntime.SurfaceView(app, baseConfig: base)
        defer { pane.releaseSession() }
        let surface = try #require(pane.surfaceModel)
        let drawing = try #require(surface.callbackContext.presentation.drawing)
        surface.setSize(width: 640, height: 320)
        surface.setVisible(true)
        func center() async throws -> [UInt8] {
            try await NativeTestWait.until("wallpaper ready", timeout: .seconds(5), polling: .milliseconds(5),
                diagnostics: { NativeTestWait.surfaceState(surface) }, {
                    surface.callbackContext.presentation.current.width == 640 && drawing.updates.channel.mailbox.pending == 0
                })
            drawing.updates.withUpdate(sequence: 0) { _ = drawing.updates.prepare() }
            let data = try pixels(#require(surface.copySnapshot()))
            let offset = (160 * 640 + 320) * 4
            return Array(data[offset..<(offset + 4)])
        }
        let initial = try await center()
        #expect(initial == [0, 0, 255, 255])
        let sample = surface.rendererResources()
        #expect(sample.gpuBackgroundAllocatedBytes > 0 && sample.cpuBackgroundLoadPeakBytes > 16)
        for repaired in [false, true] {
            if repaired { try write([0, 255, 0], type: .jpeg, to: second) }
            try config.reload(settings + "\nbackground-image = \(second.path)")
            #expect(surface.updateConfig(config))
            let color = try await center()
            if repaired {
                // JPEG may differ by one code point at the endpoints.
                #expect(color[1] >= 254 && color[0] <= 1 && color[2] <= 1 && color[3] == 255)
            } else {
                #expect(color == initial)
            }
            let usage = surface.rendererResources()
            #expect(usage.gpuBackgroundAllocatedBytes == sample.gpuBackgroundAllocatedBytes)
            #expect(usage.cpuBackgroundPendingBytes == 0)
        }
        try config.reload(settings)
        #expect(surface.updateConfig(config))
        _ = try await center()
        #expect(surface.rendererResources().gpuBackgroundAllocatedBytes == 0)
    }

    @Test func virtualKittyChildrenTrackVisibleCellsAcrossBatches() async throws {
        let config = try TemporaryConfig("cursor-style-blink = false\nshell-integration = none")
        let app = TerminalRuntime.App(configPath: config.temporaryFile.path)
        let esc = "\u{1b}"
        let virtual = "\(esc)_Ga=T,f=32,s=1,v=1,i=1,p=1,U=1,q=2,c=1,r=1;/wAA/w==\(esc)\\"
        let children = (2...41).map { id in
            "\(esc)_Ga=p,i=1,p=\(id),P=1,Q=1,H=3,V=1,c=1,r=1,q=2\(esc)\\"
        }.joined()
        func show(_ column: Int, _ marker: String) -> String {
            let output = "\(esc)[2;1H\(esc)[2K\(esc)[2;\(column)H\(esc)[38;5;1m\u{10eeee}\(esc)[0m\(esc)[6;1H\(marker)"
            return "printf %s \(Data(output.utf8).base64EncodedString()) | /usr/bin/base64 -D"
        }
        let encoded = Data((virtual + children).utf8).base64EncodedString()
        var base = TerminalRuntime.SurfaceConfiguration()
        base.command = "/bin/sh -c 'stty -echo; printf waiting; read gate; printf %s \(encoded) | /usr/bin/base64 -D; " +
            "\(show(2, "root-one")); read gate; \(show(4, "root-two")); exec /bin/cat'"
        let pane = TerminalRuntime.SurfaceView(app, baseConfig: base)
        defer { pane.releaseSession() }
        let surface = try #require(pane.surfaceModel)
        let drawing = try #require(surface.callbackContext.presentation.drawing)
        surface.setSize(width: 640, height: 320)
        surface.setVisible(true)
        let channel = drawing.updates.channel
        func wait(_ marker: String) async throws {
            try await NativeTestWait.until(marker, timeout: .seconds(5), polling: .milliseconds(5),
                diagnostics: { NativeTestWait.surfaceState(surface) }, {
                    drawing.updates.channel.read {
                        let size = drawing.updates.channel.window.pointee.screen
                        return size.width == 640 && size.height == 320
                    } && surface.readContents(viewport: false).contains(marker) && channel.mailbox.pending == 0 &&
                    surface.callbackContext.presentation.current.width == 640
                })
        }
        try await wait("waiting")
        let plane = TerminalImagePlane()
        for (marker, x) in [("root-one", Int32(1)), ("root-two", Int32(3))] {
            #expect(surface.sendKeyEvent(.init(key: .enter, text: "\r")))
            try await wait(marker)
            channel.read(demand: true) {
                let cell = channel.window.pointee.cell
                let size = KittyExtent(width: cell.width, height: cell.height)
                // Replay a consumer that already cleared the dirty flag.
                // The viewport identity alone must detect moved placeholders.
                channel.grid.activeStorage.images.dirty.pointee = false
                let previous = plane.revision
                plane.rebuild(channel.grid, cell: size)
                #expect(plane.revision == previous + 1)
                plane.rebuild(channel.grid, cell: size)
                #expect(plane.revision == previous + 1)
                #expect(plane.items.filter { $0.x == x && $0.y == 1 }.count == 1)
                #expect(plane.items.filter { $0.x == x + 3 && $0.y == 2 }.count == 40)
                // A second consumer must leave a rebuild for the live renderer.
                channel.grid.activeStorage.images.dirty.pointee = true
            }
        }
    }
}
