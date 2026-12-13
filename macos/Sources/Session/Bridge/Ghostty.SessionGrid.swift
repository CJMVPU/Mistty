import Darwin
import GhosttyKit

/// The application owns this address through the last worker join. The
/// renderer and search borrow the same grid as the parser and UI controls.
nonisolated final class SessionGrid: @unchecked Sendable {
    let lock = SessionGridLock()
    let grid: TerminalGrid
    let highlights = PaneSearchResults()
    #if !CGHOSTTY_REPLAY
    let mailbox = PaneMailbox()
    let images = TerminalPaneImages()
    let text = TerminalFrameCapture()
    private let pointer = UnsafeMutablePointer<FramePointer>.allocate(capacity: 1)
    private let composition = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: 1)
    #endif
    let address: UnsafeMutablePointer<ghostty_session_io_s>

    init?(_ grid: TerminalGrid) {
        guard let memory = calloc(1, MemoryLayout<ghostty_session_io_s>.stride) else { return nil }
        self.grid = grid
        address = memory.bindMemory(to: ghostty_session_io_s.self, capacity: 1)
        address.initialize(to: .init())
        #if !CGHOSTTY_REPLAY
        pointer.initialize(to: .init())
        composition.initialize(to: nil)
        address.pointee.input.pointer = pointer
        address.pointee.input.preedit = composition
        #endif
        address.pointee.grid = grid.state
        address.pointee.lock = Unmanaged.passUnretained(lock).toOpaque()
    }

    deinit {
        #if !CGHOSTTY_REPLAY
        if let owner = composition.pointee { releaseTerminalPreedit(owner) }
        composition.deallocate()
        pointer.deallocate()
        #endif
        address.deinitialize(count: 1)
        free(address)
    }

    var window: UnsafeMutablePointer<ghostty_pane_geometry_s> { address.pointer(to: \.geometry)! }
    var revision: UnsafeMutablePointer<UInt64> { address.pointer(to: \.revision)! }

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
        #if !CGHOSTTY_REPLAY
        let cell = window.pointee.cell
        text.capture(self, scroll: scroll)
        images.capture(grid, cell: .init(width: cell.width, height: cell.height), accepted: true)
        #endif
    }
}
