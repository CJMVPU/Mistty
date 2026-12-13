import Foundation
import GhosttyKit

extension Ghostty {
    /// Core userdata outlives its view when a pending operation retains Surface.
    /// The handle owns this context through core teardown; neither back
    /// reference owns the view or handle.
    @MainActor final class SurfaceCallbackContext {
        var exitThreshold = Duration.milliseconds(250)
        var waitAfterCommand = false
        var selectionPolicy = SessionSelectionPolicy() {
            didSet {
                inputPolicy = selectionPolicy.input
                wordCharacters = inputPolicy.wordCharacters.withUnsafeBytes { NSData(bytes: $0.baseAddress, length: $0.count) }
                pointer.links.invalidate()
                if !inputPolicy.hide { showPointer() }
            }
        }
        var inputPolicy = SessionInputPolicy()
        let keys = SessionKeys()
        let pointer = SessionPointer()
        var pointerCopy: SessionSelectionCopy?
        var mouseReporter = TerminalMouseReporter()
        var gesture = GestureState()
        var rectangleDrag = false
        var promptReply: [UInt8]?
        var commandStart: UInt64?
        private var lastBell: SuspendingClock.Instant?

        func admitBell(at now: SuspendingClock.Instant = .now) -> Bool {
            if let lastBell, lastBell.duration(to: now) < .milliseconds(100) { return false }
            lastBell = now
            return true
        }

        let clipboardGrants = KittyClipboardPermissions()
        weak var view: SurfaceView?
        weak var surface: Surface?

        // Kept alive until all core workers have joined, including deferred frees.
        let host = UnsafeMutablePointer<ghostty_session_host_s>.allocate(capacity: 1)
        private(set) var titleStorage: Data?
        let status = UnsafeMutablePointer<ghostty_session_status_s>.allocate(capacity: 1)
        private(set) var fontRegistry: FontGridRegistry?
        var fontPlan: FontGridPlan?
        private(set) var wordCharacters = NSData()
        #if CGHOSTTY_TESTING
        var refuseFontChangeForTesting = false
        #endif
        private var storage: TerminalStorage?
        var searchSignal: SessionSearchSignal? { storage?.channel.lock.search }
        var sessionGrid: SessionGrid? { storage?.channel }
        var search: SessionSearch?
        var cursorAtPrompt: Bool { storage?.cursorAtPrompt ?? false }
        private(set) var workers: (io: SessionWorker, renderer: TerminalRenderWorker)?
        let pty: SessionPTY
        nonisolated let presentation = TerminalPresentation()

        init(view: SurfaceView, pty: SessionPTY) {
            host.initialize(to: .init())
            status.initialize(to: .init())
            status.pointee.pointer_x = -1
            status.pointee.pointer_y = -1
            status.pointee.focused = true
            status.pointee.visible = true
            self.pty = pty
            self.view = view
        }

        func prepareWorkers(io: SessionWorker) -> Bool {
            guard workers == nil else { return false }
            let renderer = TerminalRenderWorker()
            workers = (io, renderer)
            return true
        }

        private var selectionTimer: Task<Void, Never>?

        /// Pointer motion, drag state and timer ticks all run on the main actor.
        /// Never enqueue catch-up ticks if the window is busy or closing.
        func updateSelectionScroll() {
            guard status.pointee.selection_scroll_active else {
                selectionTimer?.cancel()
                selectionTimer = nil
                return
            }
            guard selectionTimer == nil else { return }
            selectionTimer = Task { @MainActor [weak self] in
                while true {
                    do { try await Task.sleep(for: .milliseconds(15)) } catch { return }
                    guard !Task.isCancelled, let self else { return }
                    guard self.status.pointee.selection_scroll_active,
                          self.advanceGesture(.tick),
                          self.status.pointee.selection_scroll_active else {
                        self.status.pointee.selection_scroll_active = false
                        self.selectionTimer = nil
                        return
                    }
                }
            }
        }

        /// Take every lease before closing anything. Closing a worker can synchronously
        /// publish a last event; a second close must see an empty session.
        func closeResources() {
            status.pointee.selection_scroll_active = false
            updateSelectionScroll()
            clipboardGrants.reset()
            let workers = self.workers
            let storage = self.storage
            guard workers != nil || storage != nil else { return }
            self.workers = nil
            self.storage = nil
            defer {
                if let key = host.pointee.pane_font.key {
                    fontRegistry?.release(key)
                    host.pointee.pane_font = .init()
                }
                fontRegistry = nil
                fontPlan = nil
                status.pointee.policy = .init()
                if let storage { stopGesture(in: storage.channel.grid) }
                keys.bindings = nil
                keys.stack.removeAll()
                keys.sequence = nil
                keys.pending.removeAll()
                keys.consumed = nil
                commandStart = nil
                host.pointee.io = nil
                storage?.closeGrid()
                withExtendedLifetime(workers) {}
            }
            guard host.pointee.io != nil else { return }
            presentation.reader.withLock { $0 = nil }
            cancelAppEvents(host.pointee.app.pointee.mailbox, &host.pointee.mailbox_cancel)
            // A PTY resize can be waiting for space after the render consumer stops.
            storage?.renderMailbox.close()
            search?.stop()
            search = nil
            workers?.io.stopAndJoin()
            workers?.renderer.stopAndJoin()
            presentation.detachRenderer()
        }

        @discardableResult
        func withGrid(demand: Bool = false, _ action: (TerminalGrid) -> Bool) -> Bool {
            guard let channel = storage?.channel else { return false }
            let redraw = channel.read(demand: demand) { action(channel.grid) }
            if redraw { wakeRenderer() }
            return redraw
        }

        func postRenderer(_ command: PaneCommand) {
            _ = storage?.renderMailbox.push(command)
        }

        func resetTerminal() -> Bool {
            guard let storage else { return false }
            storage.resetTerminal(clipboardGrants)
            wakeRenderer()
            return true
        }

        func wakeRenderer() {
            guard let channel = storage?.channel else { return }
            channel.notifySearch()
            workers?.renderer.notify()
        }

        func storeTitle(_ bytes: UnsafeRawPointer, count: Int) {
            titleStorage = Data(bytes: bytes, count: count)
        }

        func replySelection(_ data: Data, destination: ghostty_clipboard_e) {
            let selector: UInt8 = switch destination {
            case GHOSTTY_CLIPBOARD_SELECTION: 115
            case GHOSTTY_CLIPBOARD_PRIMARY: 112
            default: 99
            }
            sendClipboardReply(SelectionTransfer.reply(data, selector: selector))
        }

        @discardableResult func sendClipboardReply(_ reply: Data) -> Bool {
            guard let worker = workers?.io, !status.pointee.read_only else { return false }
            return worker.enqueueWrite(count: reply.count) { reply.copyBytes(to: $0, count: reply.count) }
        }

        func reportTitle() {
            guard status.pointee.policy.title_report, !status.pointee.read_only, let worker = workers?.io else { return }
            (titleStorage ?? Data()).withUnsafeBytes { bytes in
                let title = bytes.bindMemory(to: UInt8.self)
                let count = VTQuery.titleReply(title, into: .init(start: nil, count: 0))
                worker.enqueueWrite(count: count) { _ = VTQuery.titleReply(title, into: .init(start: $0, count: count)) }
            }
        }

        func open(app: Ghostty.App, runtime: UnsafeMutablePointer<ghostty_runtime_config_s>,
                  source: ghostty_config_t, font: (plan: FontGridPlan, size: Float), launch: inout SessionLaunch,
                  traceDirectory: ghostty_launch_arg_s) -> Ghostty.Surface? {
            host.pointee.app = runtime
            host.pointee.userdata = Unmanaged.passUnretained(self).toOpaque()
            host.pointee.status = status
            guard let workers else { return nil }
            waitAfterCommand = launch.waitAfterCommand
            status.pointee.policy = launch.policy
            fontPlan = font.plan
            presentation.notifyApp.withLock { $0 = { [weak app] in app?.requestTick() } }
            guard let lease = app.fontRegistry.acquire(font.plan, size: status.pointee.layout.font) else {
                closeResources()
                return nil
            }
            fontRegistry = app.fontRegistry
            host.pointee.pane_font = lease
            status.pointee.layout.geometry.cell = lease.cell
            status.pointee.layout.layoutPadding()
            guard let storage = TerminalStorage(settings: launch.settings) else {
                closeResources()
                return nil
            }
            self.storage = storage
            guard storage.openGrid(layout: status.pointee.layout, launch: &launch) else {
                closeResources()
                return nil
            }
            #if CGHOSTTY_TESTING
            app.onTerminalGridForTesting?(storage)
            #endif
            guard storage.configureIO(host: host) else {
                closeResources()
                return nil
            }
            #if CGHOSTTY_TESTING
            app.onTerminalEngineForTesting?(self)
            #endif
            guard workers.io.prepareCommands(grid: storage.controls(renderer: workers.renderer, worker: workers.io, pty: pty)),
                  let drawing = presentation.attachRenderer(host: host, channel: storage.channel, config: source, worker: workers.renderer, compression: launch.grid.scrollback_compression,
                                                             traceDirectory: traceDirectory) else {
                closeResources()
                return nil
            }
            #if CGHOSTTY_TESTING
            app.onPreparedSessionForTesting?(self)
            #endif
            // Both workers must see the initial terminal and pixel sizes on their first drain.
            guard publishGeometry() else { closeResources(); return nil }
            let geometry = status.pointee.layout.geometry
            let grid = status.pointee.layout.grid
            let size = winsize(ws_row: grid.rows, ws_col: grid.columns,
                               ws_xpixel: UInt16(clamping: UInt64(grid.columns) * UInt64(geometry.cell.width)),
                               ws_ypixel: UInt16(clamping: UInt64(grid.rows) * UInt64(geometry.cell.height)))
            let events = SessionEvents(destination: Unmanaged<AppEventMailbox>.fromOpaque(runtime.pointee.mailbox).takeUnretainedValue(),
                                       sessionID: status.pointee.session_id, cancellation: UnsafePointer(host.pointer(to: \.mailbox_cancel)!),
                                       clipboardGrants: clipboardGrants, wake: { [weak app] in app?.requestTick() })
            let output = storage.output(worker: workers.io, renderer: workers.renderer, events: events, trace: drawing.trace)
            let startup = SessionWorker.Startup(pty: pty, size: size, output: output, wakeApplication: { [weak app] in app?.requestTick() })
            guard drawing.start() == 0,
                  workers.io.start(startup) else {
                closeResources()
                return nil
            }
            let layout = status.pointee.layout
            let fontSize = font.size
            if fontSize != 0 {
                var font = layout.font
                font.points = fontSize
                guard loadFont(font) else {
                    closeResources()
                    return nil
                }
            }
            status.pointee.core_started = true
            let surface = Ghostty.Surface(cSurface: UnsafeMutableRawPointer(host), app: app, callbackContext: self)
            surface.publishMetrics(defaultWindowSize: layout.initialWindowSize)
            if let titleStorage, let title = String(data: titleStorage, encoding: .utf8) { view?.setTitle(title) }
            return surface
        }

        isolated deinit {
            host.deinitialize(count: 1)
            host.deallocate()
            status.deinitialize(count: 1)
            status.deallocate()
        }
    }
}
