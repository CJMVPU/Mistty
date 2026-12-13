/// Captures are serialized by the grid lock, including synchronized-output
/// boundaries on the input thread. A displayed frame retains only owned rows.
nonisolated final class TerminalFrameCapture {
    private var current: TerminalViewportFrame?
    private var lastBottom: ScreenIdentity.Position?
    private var pending = false

    func capture(_ channel: SessionGrid, scroll: Bool) {
        current = snapshot(channel, scroll: scroll)
        pending = true
    }

    func take(_ channel: SessionGrid, scroll: Bool, now: UInt64, playback: inout PanePlayback) -> TerminalViewportFrame? {
        let grid = channel.grid
        let held = grid.modes.pointee.enabled(.synchronizedOutput)
        guard !held || pending else { return nil }
        let cell = channel.window.pointee.cell
        let extent = KittyExtent(width: cell.width, height: cell.height)
        if pending {
            channel.images.update(grid, cell: extent, captured: true, now: now, playback: &playback)
            pending = false
        }
        if !held {
            current = snapshot(channel, scroll: scroll)
            channel.images.update(grid, cell: extent, captured: false, now: now, playback: &playback)
        }
        return current
    }

    private func snapshot(_ channel: SessionGrid, scroll: Bool) -> TerminalViewportFrame {
        let read = SurfaceTextRead(view: channel.grid.textView())
        let identity = ScreenIdentity.Content(read)
        if scroll && (lastBottom?.node != identity.bottom.node || lastBottom?.y != identity.bottom.y) {
            lastBottom = identity.bottom
            read.view.navigateViewport(.active, 0)
            channel.notifySearch()
        }
        return TerminalViewportFrame(grid: channel.grid, read: read, identity: identity,
                                     mouse: channel.address.pointee.input.pointer.pointee, previous: current)
    }
}
