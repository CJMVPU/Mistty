import Foundation
import Metal
import os
import Synchronization

/// One terminal frame in flight. The pane reserves the slot before recording and
/// makes this exact slot available again only after the completion callback.
nonisolated final class TerminalFrameSlot: @unchecked Sendable {
    // The encoding thread exclusively owns the reserved slot’s cell buffers and geometry.
    let grayscale: AtlasTexture
    let color: AtlasTexture
    let parameters: TerminalFrameParameters
    let cells: TerminalCellUpload
    private let allocator: any MTL4CommandAllocator
    private let buffer: any MTL4CommandBuffer
    private let arguments: any MTL4ArgumentTable
    private let residency: any MTLResidencySet
    private let retained = NSMutableSet()
    private let snapshotComplete = DispatchSemaphore(value: 0)
    private let snapshotHealthy = Mutex(true)
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Mistty", category: "renderer")

    init?(device: any MTLDevice) {
        let descriptor = MTL4ArgumentTableDescriptor()
        descriptor.maxBufferBindCount = 3
        descriptor.maxTextureBindCount = 2
        guard let allocator = device.makeCommandAllocator(), let buffer = device.makeCommandBuffer(),
              let arguments = try? device.makeArgumentTable(descriptor: descriptor),
              let residency = try? device.makeResidencySet(descriptor: .init()) else { return nil }
        guard let cells = TerminalCellUpload(device: device), let parameters = TerminalFrameParameters(device: device) else { return nil }
        guard let grayscale = AtlasTexture(device: device, kind: .glyphMask),
              let color = AtlasTexture(device: device, kind: .colorGlyph) else { return nil }
        self.grayscale = grayscale
        self.color = color
        self.parameters = parameters
        self.cells = cells
        self.allocator = allocator
        self.buffer = buffer
        self.arguments = arguments
        self.residency = residency
    }

    func begin() {
        allocator.reset()
        buffer.beginCommandBuffer(allocator: allocator)
    }

    func renderPass(target: any MTLTexture, clear: Bool, viewport: MTLViewport?, clip: MTLScissorRect?) -> TerminalRenderPass? {
        TerminalRenderPass(buffer: buffer, arguments: arguments, residency: residency, retained: retained,
                           target: target, clear: clear, viewport: viewport, clip: clip)
    }

    func abort() {
        buffer.endCommandBuffer()
        retireResources()
    }

    /// Snapshots wait for GPU writes before reading shared pixels. Window
    /// submissions return immediately and retire their resources on feedback.
    func submit(to queue: any MTL4CommandQueue, snapshot: Bool, acquired: (UInt64) -> Void,
                completed: @escaping @Sendable (UInt64, Bool, Double) -> Void) -> Bool {
        residency.commit()
        let bytes = UInt64(residency.allocatedSize)
        acquired(bytes)
        buffer.useResidencySet(residency)
        buffer.endCommandBuffer()
        let options = MTL4CommitOptions()
        options.addFeedbackHandler { [self] feedback in
            let healthy = feedback.error == nil
            if let error = feedback.error { Self.logger.error("MisttyGPU submission failed: \(error)") }
            retireResources()
            completed(bytes, healthy, feedback.gpuEndTime - feedback.gpuStartTime)
            if snapshot {
                snapshotHealthy.withLock { $0 = healthy }
                snapshotComplete.signal()
            }
        }
        queue.commit([buffer], options: options)
        if snapshot {
            snapshotComplete.wait()
            return snapshotHealthy.withLock { $0 }
        }
        return true
    }

    private func retireResources() {
        retained.removeAllObjects()
        residency.removeAllAllocations()
    }
}

nonisolated extension TerminalFrameSlot {
    final class AtlasTexture {
        private let kind: TerminalGPUResources.TextureKind
        private(set) var texture: any MTLTexture
        var version: UInt = 0

        init?(device: any MTLDevice, kind: TerminalGPUResources.TextureKind) {
            guard let initial = TerminalGPUResources.makeTexture(device: device, kind: kind, width: 1, height: 1,
                                                                 pixels: .init(start: nil, count: 0)) else { return nil }
            self.kind = kind
            self.texture = initial
        }

        /// The font grid lends its atlas under a shared lock. Commit replacements only after uploading every texel.
        func sync(_ atlas: TerminalGlyphAtlas) -> Int? {
            guard atlas.depth == kind.bytesPerPixel else { return nil }
            guard version != atlas.version else { return 0 }
            let size = Int(atlas.size)
            let copied: Int
            if size != texture.width {
                guard let replacement = TerminalGPUResources.makeTexture(device: texture.device, kind: kind, width: size, height: size,
                                                                         pixels: atlas.pixelPlane) else { return nil }
                texture = replacement
                copied = atlas.pixelPlane.count
            } else {
                let written = withUnsafeTemporaryAllocation(of: AtlasRegion.self, capacity: 8) { regions -> Int? in
                    let count = atlas.changes(since: version, into: regions)
                    let updates = regions.prefix(count).lazy.map { MTLRegionMake2D(Int($0.x), Int($0.y), Int($0.width), Int($0.height)) }
                    return TerminalGPUResources.upload(texture: texture, pixels: atlas.pixelPlane, regions: updates)
                }
                guard let written else { return nil }
                copied = written
            }
            version = atlas.version
            return copied
        }
    }
}

/// Reservation and completion can arrive on different Metal queues. A claim always selects a retired slot.
nonisolated final class TerminalFramePool: @unchecked Sendable {
    let slots: [TerminalFrameSlot]
    private let condition = NSCondition()
    private var free: UInt8 = 0b111
    private var last = 0

    init?(device: any MTLDevice) {
        var slots: [TerminalFrameSlot] = []
        for _ in 0..<3 {
            guard let slot = TerminalFrameSlot(device: device) else { return nil }
            slots.append(slot)
        }
        self.slots = slots
    }

    func claim(wait: Bool) -> Int? {
        condition.lock()
        defer { condition.unlock() }
        while free == 0 {
            guard wait else { return nil }
            condition.wait()
        }
        repeat { last = (last + 1) % slots.count } while free & (1 << last) == 0
        free &= ~(1 << last)
        return last
    }

    func retire(_ index: Int) {
        condition.lock()
        precondition(free & (1 << index) == 0)
        free |= 1 << index
        condition.broadcast()
        condition.unlock()
    }

    /// The pane's draw lock prevents new reservations while the owner drains submitted work.
    func waitForRetirement() {
        condition.lock()
        while free != 0b111 { condition.wait() }
        condition.unlock()
    }
}
