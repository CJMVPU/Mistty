import CoreGraphics
import Darwin
import Metal
import QuartzCore

nonisolated struct TerminalPaneDrawing {
    let reader: PaneReader
    let presentation: TerminalPresentation
    let trace: TerminalFrameTrace?

    func draw(texture: any MTLTexture, queue: any MTL4CommandQueue, rect: CGRect, clip: CGRect,
              generation: UInt64, frame: CompositorFrame) -> CompositorResult {
        let region = PaneRegion(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height,
                                clip_x: UInt(clip.minX), clip_y: UInt(clip.minY), clip_width: UInt(clip.width),
                                clip_height: UInt(clip.height), generation: generation)
        var result: CompositorResult = []
        reader.withUpdates(sequence: frame.sequence) { update in
            let demand = reader.cycle.demand
            var prepare = false
            if !frame.snapshot {
                demand.request(UInt64(update.takeSearch()))
                prepare = demand.begin(pending: update.pending)
                let requests = demand.requests
                if prepare && (requests > 0 || update.pending) {
                    let start = trace == nil ? 0 : clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
                    guard update.prepare() else {
                        result = update.failedAttempt(demand)
                        return
                    }
                    demand.prepared()
                    trace?.update(requests: requests, sequence: frame.sequence, duration: clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start, tick: frame.traceTick)
                }
            }
            reader.withStorage { storage in
                guard abs(region.width - Double(storage.width)) <= 1, abs(region.height - Double(storage.height)) <= 1 else {
                    result = [.geometryMismatch, .needsFrame]
                    return
                }
                if storage.generation != generation {
                    storage.generation = generation
                    storage.rebuilt = true
                }
                let sequence = storage.sequence
                let submissions = storage.submissions
                let delta = frame.targetTime - CACurrentMediaTime()
                let predicted = Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9 + (delta.isFinite ? max(0, delta) : 0)
                let (status, animated) = withUnsafePointer(to: region) { region in
                    storage.encode(texture: texture, queue: queue, scaled: nil, region: region, time: predicted,
                                   snapshot: frame.snapshot)
                }
                if status == PaneEncoding.busy {
                    result = [.needsFrame]
                } else if status != PaneEncoding.prepared {
                    result = frame.snapshot ? [.failed] : update.failedAttempt(demand)
                } else if !frame.snapshot {
                    if storage.submissions != submissions { result.insert(.repaint) }
                    if storage.sequence != sequence {
                        result.insert(.composed)
                        trace?.emit("pane_content", update.outputRevision, frame.sequence, 0)
                    }
                    if prepare && (animated || storage.rebuilt || demand.canRetry(pending: update.pending)) { result.insert(.needsFrame) }
                }
            }
            if !frame.snapshot && !prepare && result.contains(.geometryMismatch) { result.remove(.needsFrame) }
        }
        return result
    }

    func snapshot(using renderer: TerminalSnapshotRenderer, limit: UInt32) -> CGImage? {
        var result: TerminalSnapshotRenderer.Targets?
        reader.withStorage { storage in
            guard storage.width > 0, storage.height > 0, let format = MTLPixelFormat(rawValue: UInt(storage.format)) else { return }
            presentation.waitForSubmissions()
            guard let targets = renderer.prepare(width: storage.width, height: storage.height, format: format, limit: limit) else { return }
            if storage.encode(texture: targets.target, queue: targets.queue, scaled: targets.scaled,
                              region: nil, time: 0, snapshot: true).status == PaneEncoding.prepared {
                result = targets
            }
        }
        return result?.image
    }
}

private nonisolated extension PaneUpdateCycle {
    func failedAttempt(_ demand: PaneFrameDemand) -> CompositorResult {
        pending = true
        return demand.canRetry(pending: true) ? [.failed, .needsFrame] : [.failed]
    }
}
