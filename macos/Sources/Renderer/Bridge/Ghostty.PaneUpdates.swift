import Foundation
import GhosttyKit
import os

nonisolated struct PaneFrameState {
    var now_ns: UInt64 = 0
    var output_revision: UInt64 = 0
    var playback = PanePlayback()
    var cursor_visible = true
    var blink_needed = false
    var pending = false
}

/// The worker and compositor share this gate. Terminal and scene locks nest inside it.
nonisolated final class PaneUpdateCycle: @unchecked Sendable {
    let host: UnsafeMutablePointer<ghostty_session_host_s>
    let scene: TerminalPaneScene?
    private var settings: ghostty_render_scene_settings_s
    private var frame = PaneFrameState()
    private var highlights = PaneHighlights()
    private var compress: Bool
    var pending = false
    var outputRevision: UInt64 { frame.output_revision }
    let channel: SessionGrid
    private let worker: TerminalRenderWorker
    private let gate = NSLock()
    private weak var presentation: TerminalPresentation?
    let demand = PaneFrameDemand()
    let trace: TerminalFrameTrace?
    private var ready = false
    private var lastActivity: UInt64?

    init(host: UnsafeMutablePointer<ghostty_session_host_s>, scene: TerminalPaneScene?, channel: SessionGrid,
         worker: TerminalRenderWorker, trace: TerminalFrameTrace?, compression: Bool,
         presentation: TerminalPresentation? = nil) {
        self.presentation = presentation
        self.channel = channel
        self.worker = worker
        self.trace = trace
        self.host = host
        self.scene = scene
        self.compress = compression
        settings = .init(grid: host.pointee.pane_font.grid, geometry: host.pointee.status?.pointee.layout.geometry ?? .init(),
                         visible: true, focused: true)
        frame.cursor_visible = true
    }

    /// The compositor and worker share the gate. Only the next CPU update
    /// borrows the arrays, regardless of how many search revisions arrived.
    func takeSearch() -> UInt8 {
        guard let next = channel.highlights.take() else { return 0 }
        highlights = next
        return 1
    }

    func prepare() -> Bool {
        guard let scene else { return false }
        frame.now_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        frame.pending = pending
        scene.prepare(channel: channel, frame: &frame, highlights: highlights)
        pending = frame.pending
        refreshTimers(reset: false)
        return true
    }

    func start() -> Int32 {
        worker.start(context: Unmanaged.passUnretained(self).toOpaque()) { raw, code, bits in
            Unmanaged<PaneUpdateCycle>.fromOpaque(raw).takeUnretainedValue().receive(TerminalRenderWorker.Event(rawValue: code)!, bits)
        }
    }

    func withUpdate(sequence: UInt64, _ body: () -> Void) {
        let start = trace == nil ? 0 : clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        gate.lock()
        defer { gate.unlock() }
        if let trace { trace.emit("update_lock", clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start, sequence, 0) }
        if ready && settings.visible { body() }
    }

    private func refreshTimers(reset: Bool) {
        let delay = settings.visible ? frame.playback.remaining(at: clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) : nil
        frame.cursor_visible = worker.scheduler.update(imageDelay: delay,
            blinking: settings.visible && settings.focused && frame.blink_needed, resetBlink: reset)
    }

    func setCompression(_ enabled: Bool) {
        if enabled && !compress { lastActivity = nil }
        compress = enabled
    }

    private func setPriority() {
        let result = TerminalRenderWorker.setPriority(visible: settings.visible, focused: settings.focused)
        if result != 0 { Logger(subsystem: "Mistty", category: "renderer").error("Render worker priority failed: \(result)") }
    }

    private func apply(_ command: PaneCommand) -> Bool {
        var timers: Bool?
        var style: PaneStyleUpdate?
        switch command {
        case .crash: fatalError("Render worker crash requested")
        case .blink:
            refreshTimers(reset: true)
            return true
        case .focus(let focused):
            guard settings.focused != focused else { return true }
            settings.focused = focused
            setPriority()
            timers = focused
        case .visible(let visible):
            guard settings.visible != visible else { return true }
            settings.visible = visible
            setPriority()
            if !visible { timers = false }
        case .resize(let size):
            settings.geometry = size
        case .font(let grid, _, _):
            settings.grid = grid
            let metrics = grid.assumingMemoryBound(to: ghostty_font_grid_s.self).pointee.metrics
            settings.geometry.cell = .init(width: metrics.cell_width, height: metrics.cell_height)
        case .style(let next):
            style = next
            timers = false
        }
        scene?.configure(settings, style: style)
        if case .font(let grid, _, _) = command { presentation?.publishFont(grid) }
        if let style {
            setCompression(style.compiled.compress)
        }
        if let timers { refreshTimers(reset: timers) }
        return true
    }

    private func requestFrame(searchChanges: UInt8 = 0) {
        guard ready && settings.visible else { return }
        demand.request(1 + UInt64(searchChanges))
        presentation?.requestFrame()
    }

    private func receive(_ event: TerminalRenderWorker.Event, _ bits: UInt8) -> UInt16 {
        // Compression shares the terminal's lock with the parser. It never takes the compositor gate.
        if event == .compress { return compressionDelay(step: true, scheduled: true) }
        return gate.withLock {
            switch event {
            case .start:
                setPriority()
                refreshTimers(reset: false)
                ready = true
                worker.notify()
            case .mailbox:
                let more = autoreleasepool { channel.mailbox.drain(apply) }
                if more { worker.notify() }
                requestFrame(searchChanges: takeSearch())
                return compressionDelay(step: false, scheduled: bits != 0)
            case .timer:
                frame.cursor_visible = bits & 4 != 0
                if bits & 1 != 0 { trace?.emit("timer", 1, 1, 0) }
                if bits & 3 != 0 { requestFrame() }
            case .finish:
                ready = false
                // Keep borrowed slot addresses alive until the scene is detached.
                scene?.gpu.frames?.waitForRetirement()
            case .compress: break
            }
            return 0
        }
    }

    func compressionDelay(step: Bool, scheduled: Bool) -> UInt16 {
        guard compress else { return 0 }
        let expected = step ? lastActivity : nil
        guard let sample = channel.lock.tryRead({ channel.grid.scanPrimaryHistory(expected: expected) }) else {
            return step || !scheduled ? 250 : 0
        }
        if expected == sample.activity { return sample.pending ? 1 : 0 }
        guard lastActivity != sample.activity else { return 0 }
        lastActivity = sample.activity
        return 250
    }
}

typealias PanePlayback = ghostty_pane_playback_s

nonisolated extension ghostty_pane_playback_s {
    mutating func sample(at now: UInt64) -> UInt64 {
        if !started {
            started = true
            origin_ns = now
        }
        return (now - origin_ns) / 1_000_000
    }

    func remaining(at now: UInt64) -> UInt64? {
        guard started && pending else { return nil }
        let elapsed = (now - origin_ns) / 1_000_000
        return elapsed < deadline_ms ? deadline_ms - elapsed : 0
    }
}
