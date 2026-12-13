import GhosttyKit

typealias PaneRegion = ghostty_compositor_region_s
nonisolated enum PaneEncoding {
    static let busy: UInt8 = 1
    static let failed: UInt8 = 2
    static let prepared: UInt8 = 0
}

/// Neither closure nor any borrowed storage escapes its host lock.
nonisolated struct PaneReader: @unchecked Sendable {
    let cycle: PaneUpdateCycle

    func withUpdates(sequence: UInt64, _ body: (PaneUpdateCycle) -> Void) {
        cycle.withUpdate(sequence: sequence) { body(cycle) }
    }

    func withStorage(_ body: (TerminalPaneScene) -> Void) {
        guard let scene = cycle.scene else { return }
        scene.lock.withLock { body(scene) }
    }
}
