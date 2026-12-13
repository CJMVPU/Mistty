/// The grid lock protects the two CPU planes. Only the draw lock protects
/// the live plane. Transfer always runs with both locks in that order.
nonisolated final class TerminalPaneImages {
    let live = TerminalImagePlane()
    let wallpaper = TerminalWallpaper()
    private(set) var cache = TerminalImagePlane()
    private(set) var pending: TerminalImagePlane?

    func capture(_ grid: TerminalGrid, cell: KittyExtent, accepted: Bool) {
        pending = nil
        guard accepted else { return }
        cache.rebuild(grid, cell: cell, capture: true)
        if let snapshot = cache.snapshot() {
            pending = snapshot
        } else {
            // A failed clone must not pair an old image with a newer row delta.
            // Move the CPU cache itself and reconstruct it at the next boundary.
            pending = cache
            cache = TerminalImagePlane()
        }
    }

    func update(_ grid: TerminalGrid, cell: KittyExtent, captured: Bool, now: UInt64, playback: inout PanePlayback) {
        playback.pending = false
        playback.deadline_ms = 0
        if captured {
            if let pending { live.adopt(pending) }
            pending = nil
            return
        }

        let view = grid.activeStorage.images
        let images = view.images.pointee
        if images.count > 0 {
            let time = playback.sample(at: now)
            let delay = images.tick(time, generation: &view.generation.pointee, dirty: &view.dirty.pointee)
            if delay > 0 {
                playback.pending = true
                playback.deadline_ms = time + UInt64(delay)
            }
        }
        live.rebuild(grid, cell: cell)
    }
}
