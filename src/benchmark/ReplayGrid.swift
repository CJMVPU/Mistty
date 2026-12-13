import Foundation
import GhosttyKit
import os

nonisolated enum Ghostty {
    static let logger = Logger(subsystem: "terminal.replay", category: "vt")
}

// Use the same 4096-byte paths as the PTY. No child, app queue delivery or
// terminal reply is permitted during replay of an untrusted byte stream.
final class ReplayGrid {
    // Legacy benchmark geometry uses a byte budget, subject to the minimum
    // viewport page allocation. Formatter replays explicitly retain all history.
    static let defaultHistoryBytes = 10_000
    #if CGHOSTTY_TEST_NATIVE
    let capture = SessionCapture()
    #endif
    let grid: TerminalGrid
    let channel: SessionGrid
    private let worker: SessionWorker
    private let stream: SessionVTStream
    private let decoder: UnsafeMutablePointer<SessionDecoder>
    private let scalars: UnsafeMutablePointer<UInt32>
    private let cancelled: UnsafeMutablePointer<Bool>

    init(columns: UInt16, rows: UInt16, budget: Int? = nil, images: Bool = false) throws {
        var defaults = ghostty_session_defaults_s()
        #if CGHOSTTY_TEST_NATIVE
        defaults.policy.clipboard_write = 1
        defaults.clipboard_write_limit = 4096
        defaults.color_depth = 16
        #endif
        defaults.grid.cursor_style = CursorShape.block.rawValue
        defaults.grid.has_scrollback_bytes = budget != nil
        defaults.grid.scrollback_bytes = budget ?? 0
        defaults.grid.image_budget = images ? 320_000_000 : 0
        let cell = SessionCellSize(width: images ? 10 : 0, height: images ? 20 : 0)
        guard let grid = TerminalGrid(), let channel = SessionGrid(grid),
              grid.open(size: (columns, rows), cell: cell, defaults: defaults.grid) else {
            throw ReplayError("Unable to allocate terminal \(columns)x\(rows)")
        }
        // Disable file, temporary-file and shared-memory access, including on the alternate screen.
        grid.primaryStorage.record.pointee.kitty_images.image_limits = .init()
        self.grid = grid
        self.channel = channel
        let decoder = UnsafeMutablePointer<SessionDecoder>.allocate(capacity: 1)
        decoder.initialize(to: .init())
        self.decoder = decoder
        scalars = .allocate(capacity: terminalReadChunk)
        scalars.initialize(repeating: 0, count: terminalReadChunk)
        cancelled = .allocate(capacity: 1)
        cancelled.initialize(to: true)
        worker = SessionWorker()
        #if CGHOSTTY_TEST_NATIVE
        let events = SessionEvents(destination: AppEventMailbox(), sessionID: 0, cancellation: UnsafePointer(cancelled),
                                   clipboardGrants: capture.grants, wake: {}, capture: capture)
        #else
        let events = SessionEvents(destination: AppEventMailbox(), sessionID: 0, cancellation: UnsafePointer(cancelled), wake: {})
        #endif
        let dispatch = SessionVTDispatch(decoder: decoder, grid: grid, settings: .init(.init(defaults, dark: false)),
                                         worker: worker, events: events, strings: .init())
        stream = SessionVTStream(dispatch: dispatch, scalars: scalars)
        channel.window.pointee.cell = .init(width: 1, height: 1)
        channel.window.pointee.screen = .init(width: UInt32(columns), height: UInt32(rows))
    }

    deinit {
        OSCReceiver.reset(&decoder.pointee.capture, keepColorCache: false)
        decoder.deinitialize(count: 1)
        decoder.deallocate()
        scalars.deinitialize(count: terminalReadChunk)
        scalars.deallocate()
        cancelled.deinitialize(count: 1)
        cancelled.deallocate()
        grid.close()
    }

    func feed(_ data: Data, chunk: Int = terminalReadChunk) {
        data.withUnsafeBytes { input in
            var start = 0
            while start < input.count {
                let end = start + min(input.count - start, chunk)
                channel.read { stream.consume(.init(rebasing: input[start..<end]), publication: channel) }
                start = end
            }
        }
    }
}
