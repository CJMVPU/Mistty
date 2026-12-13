import CoreText
import Foundation
import Metal
import Synchronization

/// Per-surface values updated by the renderer and its Metal completion handlers.
/// Readers keep a coherent copy while the worker resizes or replaces a font grid.
nonisolated final class TerminalPresentation: Sendable {
    struct Configuration {
        let width: UInt32
        let height: UInt32
        let format: UInt32
        let latency: Float
        let tracing: Bool

        var pane: CompositorSurfaceInfo {
            .init(width: width, height: height, pixelFormat: MTLPixelFormat(rawValue: UInt(format)))
        }
    }

    struct Feedback: Sendable {
        var healthy: Bool?
        var scrollbar: (total: UInt64, offset: UInt64, length: UInt64)?
    }
    // GPU completion must never wait for the App queue. Take the latest
    // updates on the next tick and preserve scroll hit testing independently.
    let feedback = Mutex(Feedback())
    let scrollHit = Mutex(ScrollHitFrame())
    let notifyApp = Mutex<(@Sendable () -> Void)?>(nil)

    func publishHealth(_ healthy: Bool) {
        feedback.withLock { $0.healthy = healthy }
        notifyApp.withLock { $0 }?()
    }

    func publishScrollbar(total: UInt64, offset: UInt64, length: UInt64) {
        feedback.withLock { $0.scrollbar = (total, offset, length) }
        notifyApp.withLock { $0 }?()
    }

    func publishHit(_ frame: ScrollHitFrame) {
        scrollHit.withLock { $0 = frame }
    }

    func flushFeedback() -> Feedback {
        feedback.withLock { pending in
            defer { pending = Feedback() }
            return pending
        }
    }

    @MainActor var drawing: PaneDrawing?
    let trace = Mutex<TerminalFrameTrace?>(nil)
    let reader = Mutex<PaneReader?>(nil)
    private let configuration = Mutex(Configuration(width: 0, height: 0, format: 0, latency: 0, tracing: false))
    // CTFont is immutable and may be retained across drawing and AppKit threads.
    private struct Face: @unchecked Sendable { let font: CTFont }
    private let primaryFont = Mutex<Face?>(nil)
    private let revision = Atomic<UInt64>(0)
    private let sink = Mutex<WindowCompositorSignal?>(nil)
    private let attachment = Atomic<UInt64>(0)
    var generation: UInt64 { attachment.load(ordering: .acquiring) }
    private let submissions = DispatchGroup()
    private let inFlight = Mutex((current: UInt64(0), peak: UInt64(0)))
    var residency: (current: UInt64, peak: UInt64) { inFlight.withLock { $0 } }

    /// Attachment and new submissions serialize on the surface compositor gate.
    /// Wait here on a window worker while GPU feedback may still use the old pane.
    func attach(_ signal: WindowCompositorSignal?) {
        submissions.wait()
        sink.withLock { $0 = signal }
        attachment.wrappingAdd(1, ordering: .releasing)
    }

    func waitForSubmissions() { submissions.wait() }

    func requestFrame() { sink.withLock { $0?.requestFrame() } }
    func submitted(bytes: UInt64) {
        submissions.enter()
        inFlight.withLock {
            $0.current += bytes
            $0.peak = max($0.current, $0.peak)
        }
    }

    var current: Configuration { configuration.withLock { $0 } }
    var presentedRevision: UInt64 { revision.load(ordering: .acquiring) }

    func configure(_ value: Configuration) { configuration.withLock { $0 = value } }
    func setFont(_ font: CTFont?) { primaryFont.withLock { $0 = font.map(Face.init) } }

    func font(scale: CGFloat) -> CTFont? {
        guard let font = primaryFont.withLock({ $0?.font }) else { return nil }
        return CTFontCreateCopyWithAttributes(font, CTFontGetSize(font) / scale, nil, nil)
    }

    func completed(bytes: UInt64, healthy: Bool, snapshot: Bool) {
        inFlight.withLock { $0.current -= bytes }
        if healthy && !snapshot { revision.wrappingAdd(1, ordering: .releasing) }
        submissions.leave()
    }
}
