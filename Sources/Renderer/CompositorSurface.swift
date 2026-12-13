import CoreGraphics
import Metal

nonisolated struct CompositorSurfaceInfo {
    let width: UInt32
    let height: UInt32
    let pixelFormat: MTLPixelFormat?
}

nonisolated struct CompositorFrame {
    let targetTime: Double
    let sequence: UInt64
    var snapshot = false
    var traceTick: TerminalFrameTrace.Tick?
}

/// The window worker retains panes until their submitted GPU work retires.
nonisolated protocol CompositorSurface: AnyObject, Sendable {
    var compositorLatency: Float { get }
    var compositorTracing: Bool { get }
    var compositorInfo: CompositorSurfaceInfo { get }
    func requestCompositor(_ sink: WindowCompositorSignal)
    func removeCompositor(_ sink: WindowCompositorSignal)
    func retireCompositor(_ sink: WindowCompositorSignal)
    func ownsCompositor(_ sink: WindowCompositorSignal) -> Bool
    func withCompositor<T>(_ sink: WindowCompositorSignal, _ body: () throws -> T) rethrows -> T?
    func renderCompositor(texture: any MTLTexture, queue: any MTL4CommandQueue,
                          rect: CGRect, clip: CGRect, frame: CompositorFrame) -> CompositorResult
    func traceCompositor(stage: TerminalFrameTrace.WindowStage, sequence: UInt64, time: Double, prediction: Double)
}

extension CompositorSurface {
    nonisolated func traceCompositor(stage: TerminalFrameTrace.WindowStage, sequence: UInt64, time: Double) {
        traceCompositor(stage: stage, sequence: sequence, time: time, prediction: 0)
    }
}
