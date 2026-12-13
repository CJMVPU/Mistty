/// The renderer, parser and UI share this grid through the final worker join.
/// Mutable properties are protected by the grid lock.
nonisolated final class SessionGrid: @unchecked Sendable {
    let lock = SessionGridLock()
    let grid: TerminalGrid
    let highlights = PaneSearchResults()
    #if !MISTTY_REPLAY
    let mailbox = PaneMailbox()
    let images = TerminalPaneImages()
    let text = TerminalFrameCapture()
    #endif
    var window = PaneGeometry()
    var revision: UInt64 = 0

    init(_ grid: TerminalGrid) { self.grid = grid }

    func read<T>(demand: Bool = false, _ body: () -> T) -> T {
        lock.acquire(demand: demand)
        defer { lock.release(demand: demand) }
        return body()
    }

    func withOutput(_ body: () -> Bool) {
        lock.acquire()
        defer {
            lock.release()
            lock.yieldToDemand()
        }
        if body() { notifySearch() }
    }

    func notifySearch() {
        lock.search.notify()
    }

    func captureFrame(scroll: Bool) {
        #if !MISTTY_REPLAY
        let cell = window.cell
        text.capture(self, scroll: scroll)
        images.capture(grid, cell: .init(width: cell.width, height: cell.height), accepted: true)
        #endif
    }
}
