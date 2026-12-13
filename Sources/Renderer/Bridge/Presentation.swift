import CoreText
import Metal

nonisolated extension TerminalPresentation {
    func publishFont(_ raw: UnsafeRawPointer) {
        let grid = raw.assumingMemoryBound(to: RenderFontGrid.self).pointee
        let lock = grid.lock.assumingMemoryBound(to: pthread_rwlock_t.self)
        let faces = Unmanaged<ConfiguredFontFaces>.fromOpaque(grid.faces).takeUnretainedValue()
        precondition(pthread_rwlock_rdlock(lock) == 0)
        let font = faces.loadedFace(0)?.font
        precondition(pthread_rwlock_unlock(lock) == 0)
        setFont(font)
    }
}

/// The pane retains its current style through the final row rebuild.
nonisolated final class PaneStyleUpdate {
    let compiled: RenderTextStyle
    let wallpaper: TerminalWallpaper.Style

    let features: [OpenTypeFeature]

    init?(_ source: UnsafeMutableRawPointer) {
        let view = ConfigurationDisplay(config: source, fields: ConfigurationStorage.optionFields)
        compiled = view.renderOptions()
        wallpaper = view.wallpaper()
        guard let parsed = try? view.openTypeFeatures() else { return nil }
        features = parsed
    }
}

@MainActor final class PaneDrawing {
    let gpu: PaneGPU
    let scene: TerminalPaneScene
    let updates: PaneUpdateCycle
    let trace: TerminalFrameTrace?

    init?(presentation: TerminalPresentation, host: UnsafeMutablePointer<SessionHost>, channel: SessionGrid, config: UnsafeMutableRawPointer,
          worker: TerminalRenderWorker, compression: Bool, traceDirectory: LaunchArg) {
        guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory,
              let grid = host.pointee.pane_font.grid,
              let style = PaneStyleUpdate(config) else { return nil }
        presentation.publishFont(grid)
        gpu = PaneGPU(device: device, channel: channel)
        channel.images.wallpaper.configure(style.wallpaper)
        trace = TerminalFrameTrace.open(directory: traceDirectory.bytes.map { .init(start: $0, count: traceDirectory.count) })
        scene = TerminalPaneScene(gpu: gpu, presentation: presentation, trace: trace, style: style, grid: grid,
                                  geometry: host.pointee.status?.pointee.layout.geometry ?? .init())
        updates = PaneUpdateCycle(host: host, scene: scene, channel: channel, worker: worker, trace: trace,
                                  compression: compression, presentation: presentation)
    }

    isolated deinit {
        // Also covers startup failure before the render worker was started.
        gpu.frames?.waitForRetirement()
        updates.channel.mailbox.discard()
        scene.shutdown()
        trace?.close()
    }
}

@MainActor extension TerminalPresentation {
    func attachRenderer(host: UnsafeMutablePointer<SessionHost>, channel: SessionGrid, config: UnsafeMutableRawPointer,
                        worker: TerminalRenderWorker, compression: Bool, traceDirectory: LaunchArg) -> PaneUpdateCycle? {
        guard drawing == nil, let pane = PaneDrawing(presentation: self, host: host, channel: channel, config: config, worker: worker,
                                                     compression: compression, traceDirectory: traceDirectory) else { return nil }
        trace.withLock { $0 = pane.trace }
        drawing = pane
        reader.withLock { $0 = PaneReader(cycle: pane.updates) }
        return pane.updates
    }

    func detachRenderer() {
        reader.withLock { $0 = nil }
        drawing = nil
        notifyApp.withLock { $0 = nil }
        trace.withLock { $0 = nil }
    }
}
