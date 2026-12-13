import Darwin
import GhosttyKit

extension Ghostty {
    /// Each address is stable from its first borrow until the session's workers join.
    @MainActor final class TerminalStorage {
        private final class Allocation {
            let address: UnsafeMutableRawPointer

            init?(_ layout: ghostty_terminal_allocation_s) {
                var pointer: UnsafeMutableRawPointer?
                guard layout.bytes > 0,
                      posix_memalign(&pointer, max(MemoryLayout<UnsafeRawPointer>.alignment, layout.alignment), layout.bytes) == 0,
                      let pointer else { return nil }
                address = pointer
            }

            isolated deinit { free(address) }
        }

        private let grid: TerminalGrid
        private let settings: SessionSettings
        private let parser: Allocation
        private let scalars: UnsafeMutablePointer<UInt32>
        let channel: SessionGrid
        var renderMailbox: PaneMailbox { channel.mailbox }
        private var gridOpen = false
        private var ioConfigured = false

        private var decoder: UnsafeMutablePointer<SessionDecoder> { parser.address.assumingMemoryBound(to: SessionDecoder.self) }

        init?(settings: SessionIOConfiguration) {
            self.settings = SessionSettings(settings)
            let nativeParser = MemoryLayout<SessionDecoder>.self
            let scalar = MemoryLayout<UInt32>.self
            let offset = (nativeParser.stride + scalar.alignment - 1) & ~(scalar.alignment - 1)
            let workspace = ghostty_terminal_allocation_s(bytes: offset + terminalReadChunk * scalar.stride,
                                                         alignment: max(nativeParser.alignment, scalar.alignment))
            guard let grid = TerminalGrid(), let parser = Allocation(workspace),
                  let channel = SessionGrid(grid) else { return nil }
            self.grid = grid
            self.parser = parser
            scalars = (parser.address + offset).bindMemory(to: UInt32.self, capacity: terminalReadChunk)
            scalars.initialize(repeating: 0, count: terminalReadChunk)
            self.channel = channel
            let state = parser.address.bindMemory(to: SessionDecoder.self, capacity: 1)
            state.initialize(to: .init())
        }

        func openGrid(layout: ghostty_pane_layout_s, launch: inout SessionLaunch) -> Bool {
            guard !gridOpen, grid.open(size: layout.grid, cell: layout.geometry.cell, defaults: launch.grid) else { return false }
            if let directory = launch.directory {
                let bytes = UnsafeRawPointer(directory).assumingMemoryBound(to: UInt8.self)
                if !grid.buffers.pointee.store(.directory, bytes, launch.directoryLength) {
                    Ghostty.logger.warning("Unable to store initial terminal directory")
                }
            }
            gridOpen = true
            return true
        }

        func configureIO(host: UnsafeMutablePointer<ghostty_session_host_s>) -> Bool {
            guard gridOpen, !ioConfigured else { return false }
            channel.window.pointee = host.pointee.status.pointee.layout.geometry
            host.pointee.io = channel.address
            ioConfigured = true
            return true
        }

        func controls(renderer: TerminalRenderWorker, worker: SessionWorker, pty: SessionPTY) -> any SessionGridControls {
            TerminalControls(settings: settings, renderer: renderer, worker: worker, pty: pty, channel: channel)
        }

        func output(worker: SessionWorker, renderer: TerminalRenderWorker, events: SessionEvents, trace: TerminalFrameTrace?) -> any SessionOutput {
            TerminalOutput(settings: settings, decoder: decoder, scalars: scalars, channel: channel,
                           worker: worker, renderer: renderer, events: events, trace: trace)
        }

        var cursorAtPrompt: Bool {
            guard gridOpen, ioConfigured else { return false }
            return channel.read { grid.cursorAtPrompt }
        }

        func resetTerminal(_ grants: KittyClipboardPermissions) {
            channel.read(demand: true) {
                TerminalGrid.reset(grid.state, lifetime: grid.lifetime)
                decoder.pointee.clipboard.reset()
                grants.reset()
            }
        }

        func closeGrid() {
            guard gridOpen else { return }
            grid.close()
            gridOpen = false
        }

        isolated deinit {
            OSCReceiver.reset(&decoder.pointee.capture, keepColorCache: false)
            decoder.deinitialize(count: 1)
            scalars.deinitialize(count: terminalReadChunk)
            closeGrid()
        }
    }
}

// The session joins both PTY queues before freeing this address.
private nonisolated final class TerminalOutput: SessionOutput, @unchecked Sendable {
    private let stream: SessionVTStream
    private let channel: SessionGrid
    private let trace: TerminalFrameTrace?
    private unowned let worker: SessionWorker
    private let renderer: TerminalRenderWorker
    private let decoder: UnsafeMutablePointer<SessionDecoder>
    // Accessed exclusively by the serial PTY parser.
    private var lastBlinkReset: UInt64?

    init(settings: SessionSettings, decoder: UnsafeMutablePointer<SessionDecoder>,
         scalars: UnsafeMutablePointer<UInt32>, channel: SessionGrid,
         worker: SessionWorker, renderer: TerminalRenderWorker, events: SessionEvents, trace: TerminalFrameTrace?) {
        let vt = SessionVTDispatch(decoder: decoder, grid: channel.grid, settings: settings, worker: worker, events: events, strings: .init())
        stream = SessionVTStream(dispatch: vt, scalars: scalars)
        self.decoder = decoder
        self.worker = worker
        self.renderer = renderer
        self.channel = channel
        self.trace = trace
    }

    func consume(_ bytes: UnsafeRawBufferPointer) {
        guard !worker.failed else { return }
        channel.withOutput {
            guard !worker.failed else { return false }
            apply(bytes, publication: channel)
            return true
        }
    }

    private func apply(_ bytes: UnsafeRawBufferPointer, publication: SessionGrid) {
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        if lastBlinkReset.map({ (now &- $0) / 1_000_000 > 500 }) ?? true {
            lastBlinkReset = now
            _ = channel.mailbox.push(.blink, wait: false)
        }
        stream.consume(bytes, publication: publication)
        // Handlers may have dropped the grid lock while a full mailbox drained.
        // Publish the revision and wake observers only after the final byte.
        let wakeIO = finishTerminalOutput(revision: publication.revision, pending: decoder.pointer(to: \.pending)!)
        trace?.parsed(publication.revision.pointee)
        renderer.notify()
        if wakeIO { worker.notify() }
    }

    func fail(_ code: Int32) {
        Ghostty.logger.warning("PTY read failed with errno \(code)")
        worker.publishFailure(.init(errorCode: "PtyReadFailed"))
    }

    func install(_ input: SessionInput, on writer: SessionWriter) {
        writer.install(input, context: Unmanaged.passUnretained(worker).toOpaque()) { context, code in
            Ghostty.logger.warning("Configured input failed with errno \(code)")
            Unmanaged<SessionWorker>.fromOpaque(context).takeUnretainedValue().publishFailure(.init(errorCode: "InputFailed"))
        }
    }
}

private nonisolated struct TerminalControls: SessionGridControls, @unchecked Sendable {
    let settings: SessionSettings
    let renderer: TerminalRenderWorker
    unowned let worker: SessionWorker
    let pty: SessionPTY
    let channel: SessionGrid
    var grid: TerminalGrid { channel.grid }

    func resetSynchronizedOutput() {
        channel.withOutput {
            grid.modes.pointee.set(.synchronizedOutput, enabled: false)
            return true
        }
        renderer.notify()
    }

    func apply(_ command: UnsafePointer<ghostty_io_command_s>) {
        let kind = command.pointee.kind
        if kind == GHOSTTY_IO_CLEAR_SCREEN {
            var atPrompt = false
            channel.withOutput {
                atPrompt = grid.clearScreen(history: command.pointee.flags != 0)
                return true
            }
            if atPrompt {
                var formFeed: UInt8 = 12
                _ = withUnsafeBytes(of: &formFeed) { worker.runtime?.writer?.submitCopy($0, linefeed: false) }
            }
            renderer.notify()
            return
        }
        guard kind == GHOSTTY_IO_SCROLL_VIEWPORT || kind == GHOSTTY_IO_JUMP_TO_PROMPT else {
            assertionFailure("Unexpected grid command")
            return
        }
        let command = command.pointee
        channel.withOutput {
            let offset = command.payload.offset
            let navigation = grid.navigation
            if command.kind == GHOSTTY_IO_JUMP_TO_PROMPT {
                navigation.move(offset < 0 ? .previousPrompt : .nextPrompt, offset.magnitude)
            } else {
                switch command.flags {
                case 0: navigation.move(.top, 0)
                case 1: navigation.move(.active, 0)
                case 2: navigation.move(offset < 0 ? .up : .down, offset.magnitude)
                case 3: navigation.move(.absolute, UInt(bitPattern: offset))
                default: return false
                }
            }
            return true
        }
        if kind == GHOSTTY_IO_JUMP_TO_PROMPT { renderer.notify() }
    }

    func reload(_ configuration: SessionIOConfiguration) {
        channel.withOutput {
            settings.current = configuration
            if !grid.reload(configuration.grid) {
                Ghostty.logger.warning("Failed to allocate palette, using built-in colors")
            }
            // The consumer cannot queue a report on its own full mailbox.
            if grid.modes.pointee.enabled(.reportColorScheme) {
                let report = (configuration.dark ? TerminalFixedReport.colorDark : .colorLight).text
                worker.runtime?.writer?.submitBorrowed(.init(start: report.utf8Start, count: report.utf8CodeUnitCount))
            }
            return true
        }
    }

    func reportState() -> SessionReportState {
        channel.read {
            let modes = grid.modes.pointee
            return .init(geometry: channel.window.pointee, focusEvents: modes.enabled(.focusEvent),
                         colorReports: modes.enabled(.reportColorScheme), visibilityReports: modes.enabled(.reportVisibility),
                         dark: settings.current.dark)
        }
    }

    func redraw() { renderer.notify() }
}

private nonisolated extension TerminalControls {
    struct Reflow {
        let grid: TerminalGrid
        let target: ghostty_pane_geometry_s
        let request: GridSizeRequest
        let writer: SessionWriter?
        var result = SessionPTY.ResizeResult.invalid

        mutating func run(_ committed: UnsafeMutablePointer<ghostty_pane_geometry_s>) -> Bool {
            let response = grid.resizeSession(request)
            switch TerminalGridResize.Status(rawValue: response.status)! {
            case .outOfMemory:
                // A row change may have committed before column reflow failed.
                let primary = grid.primaryStorage.scroll.history.grid.pointee
                let geometry = grid.geometry.pointee
                result = primary.rows == geometry.rows && primary.cols == geometry.cols ? .outOfMemory : .inconsistent
                return false
            case .invalid: return false
            case .resized: grid.state.pointee.flags |= TerminalGridFlags.clear
            case .unchanged: break
            }
            committed.pointee = target
            result = .committed
            if response.report {
                withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 64) { bytes in
                    let count = encodeTerminalSizeReport(0, request.rows, request.cols, target.cell.width,
                                                         target.cell.height, bytes.baseAddress!)
                    _ = writer?.submitCopy(.init(start: bytes.baseAddress, count: count), linefeed: false)
                }
            }
            return true
        }
    }

    func reflow(_ size: ghostty_pane_geometry_s, dimensions: winsize) -> SessionPTY.ResizeResult {
        let request = GridSizeRequest(cols: dimensions.ws_col, rows: dimensions.ws_row, cell_width: size.cell.width,
                                      cell_height: size.cell.height, has_pixels: true)
        var change = Reflow(grid: grid, target: size, request: request, writer: worker.runtime?.writer)
        channel.withOutput { change.run(channel.window) }
        // The renderer can need this same grid lock to free a mailbox slot.
        if change.result == .committed {
            _ = channel.mailbox.push(.resize(size))
            renderer.notify()
        }
        return change.result
    }
}

nonisolated extension TerminalControls {
    func resize(_ size: ghostty_pane_geometry_s, retry: Bool) -> Bool {
        let previous = reportState().geometry
        let target = size.ptySize
        let result = pty.resize(from: previous.ptySize, to: target, retry: retry) { reflow(size, dimensions: target) }
        switch result {
        case .committed: return true
        case .retry: return false
        case .invalid: worker.publishFailure(.init(errorCode: "InvalidValue"))
        case .outOfMemory: worker.publishFailure(.init(errorCode: "OutOfMemory"))
        case .ioctlFailed: worker.publishFailure(.init(errorCode: "IoctlFailed"))
        case .inconsistent: worker.publishFailure(.init(errorCode: "ResizeStateInconsistent"))
        }
        return true
    }
}

nonisolated extension ghostty_pane_geometry_s {
    var ptySize: winsize {
        let cells = grid
        return winsize(ws_row: cells.rows, ws_col: cells.columns,
                       ws_xpixel: UInt16(clamping: Int(screen.width) - Int(padding.left) - Int(padding.right)),
                       ws_ypixel: UInt16(clamping: Int(screen.height) - Int(padding.top) - Int(padding.bottom)))
    }
}
