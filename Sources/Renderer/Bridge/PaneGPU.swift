import Metal
import os

/// The pane retains these Metal resources. Its draw gate serializes allocation, encoding and retirement.
nonisolated final class PaneGPU {
    let device: any MTLDevice
    private(set) var frames: TerminalFramePool?
    private(set) var pipelines: TerminalPipelines?

    let channel: SessionGrid?

    init(device: any MTLDevice, channel: SessionGrid? = nil) {
        self.device = device
        self.channel = channel
    }

    func makeFrames() -> TerminalFramePool? {
        guard frames == nil, let pool = TerminalFramePool(device: device) else { return nil }
        frames = pool
        return pool
    }

    func releaseFrames() {
        frames?.waitForRetirement()
        frames = nil
    }

    func preparePipelines(format: MTLPixelFormat) -> Bool {
        do {
            pipelines = try TerminalPipelines(device: device, format: format)
            return true
        } catch {
            Logger(subsystem: Bundle.main.bundleIdentifier ?? "Mistty", category: "renderer")
                .error("MisttyGPU pipeline compilation failed: \(error)")
            return false
        }
    }

    func resetScene(discardPipelines: Bool) {
        if discardPipelines { pipelines = nil } else { pipelines?.scenes.reset() }
    }
}
