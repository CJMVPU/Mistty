import AppKit
import Testing
@testable import Mistty

@MainActor struct SurfaceLifecycleTests {
    private func view(_ app: TerminalRuntime.App, fontSize: Float? = nil) -> TerminalRuntime.SurfaceView {
        var config = TerminalRuntime.SurfaceConfiguration()
        config.fontSize = fontSize
        config.command = "/bin/cat"
        config.workingDirectory = FileManager.default.temporaryDirectory.path
        return TerminalRuntime.SurfaceView(app, baseConfig: config)
    }

    private func window() -> NSWindow {
        let result = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        result.isReleasedWhenClosed = false
        return result
    }

    @Test func bellLimitIsPerSessionAndRejectedBellsDoNotExtendIt() throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        let first = view(app)
        let second = view(app)
        let firstCore = try #require(first.surfaceModel)
        let secondCore = try #require(second.surfaceModel)
        let start = SuspendingClock.now
        #expect(firstCore.callbackContext.admitBell(at: start))
        #expect(!firstCore.callbackContext.admitBell(at: start + .milliseconds(99)))
        #expect(secondCore.callbackContext.admitBell(at: start + .milliseconds(99)))
        #expect(firstCore.callbackContext.admitBell(at: start + .milliseconds(100)))
    }

    @Test func notificationLimitsAreMeasuredFromTheLastDelivery() {
        var limiter = DesktopNotificationLimiter()
        let start = SuspendingClock.now
        func admit(_ bytes: [UInt8], after delay: Duration) -> Bool {
            bytes.withUnsafeBytes { body in
                limiter.admit(title: UnsafeRawBufferPointer(start: nil, count: 0), body: body, at: start + delay)
            }
        }
        #expect(admit([0xff], after: .zero))
        #expect(!admit([0xfe], after: .milliseconds(999)))
        #expect(admit([0xfe], after: .seconds(1)))
        #expect(!admit([0xfe], after: .milliseconds(5_999)))
        #expect(admit([0xfe], after: .seconds(6)))
    }

    @Test func attachmentMovesKeepSessionAndScopeEventMonitoring() throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        let view = view(app)
        let core = try #require(view.surfaceModel)
        let first = window()
        let second = window()
        defer { first.close(); second.close() }
        #expect(view.session.surface === core)
        #expect(!view.isMonitoringEvents)
        first.contentView = view
        #expect(view.monitoredWindow === first)
        #expect(view.isMonitoringEvents)
        view.removeFromSuperview()
        #expect(view.monitoredWindow == nil)
        #expect(!view.isMonitoringEvents)
        #expect(!view.focused)
        #expect(!view.isWindowVisible)
        #expect(view.surfaceModel === core)
        second.contentView = view
        #expect(view.monitoredWindow === second)
        #expect(view.isMonitoringEvents)
        #expect(view.surfaceModel === core)
        second.contentView = nil
        #expect(!view.isMonitoringEvents)
    }

    @Test func sessionMetadataMatchesTheChildsControllingTerminal() async throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        let id = UUID()
        var config = TerminalRuntime.SurfaceConfiguration()
        config.command = #"/bin/sh -c 'printf "session-pty %s %s" "$(/bin/ps -o pgid= -p $$ | /usr/bin/tr -d " ")" "$(/usr/bin/tty)"; exec /bin/cat'"#
        config.workingDirectory = FileManager.default.temporaryDirectory.path
        let view = TerminalRuntime.SurfaceView(app, baseConfig: config, uuid: id)
        let core = try #require(view.surfaceModel)
        #expect(view.session.id == id)
        try await NativeTestWait.until("PTY foreground group and device name", timeout: .seconds(5), polling: .milliseconds(10),
            diagnostics: { NativeTestWait.surfaceState(core, view: view) }, {
                guard let group = view.session.foregroundPID, let name = view.session.ttyName else { return false }
                return name.hasPrefix("/dev/") && core.readContents(viewport: false).contains("session-pty \(group) \(name)")
            })
        view.releaseSession()
        #expect(view.session.foregroundPID == nil)
        #expect(view.session.ttyName == nil)
    }

    @Test func childCanSwitchScreensAndRestoreItsPrimaryCursor() async throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        var config = TerminalRuntime.SurfaceConfiguration()
        let script = [
            #"stty -echo; printf "primary>"; read -r gate"#,
            #"printf "\033[?1049h\033[Halternate"; read -r gate"#,
            #"printf "\033[?1049lrestored"; exec /bin/cat"#
        ].joined(separator: "; ")
        config.command = "/bin/sh -c '\(script)'"
        let view = TerminalRuntime.SurfaceView(app, baseConfig: config)
        defer { view.releaseSession() }
        let core = try #require(view.surfaceModel)
        func waitForScreen(_ expected: String, excluding other: String) async throws {
            try await NativeTestWait.until("PTY screen containing \(expected)", timeout: .seconds(5), polling: .milliseconds(10),
                diagnostics: { NativeTestWait.surfaceState(core, view: view) }, {
                    let content = core.readContents(viewport: false)
                    return content.contains(expected) && !content.contains(other)
                })
        }
        try await waitForScreen("primary>", excluding: "alternate")
        core.sendText("\n")
        try await waitForScreen("alternate", excluding: "primary>")
        core.sendText("\n")
        try await waitForScreen("primary>restored", excluding: "alternate")
    }

    @Test func realPTYReceivesNativePasteInFIFOWithLinefeedChanges() async throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: output) }
        let payload = String(repeating: "abcdef", count: 1024)
        let expected = Data(("S\r\n" + payload + "E\r").utf8)
        var config = TerminalRuntime.SurfaceConfiguration()
        config.command = "/bin/sh -c 'stty raw -echo; printf \"\\033[20hFIRST\"; /bin/dd bs=1 count=3 2>/dev/null > \"\(output.path)\"; " +
            "printf \"\\033[20lNEXT\"; /bin/dd bs=1 count=\(payload.utf8.count + 2) 2>/dev/null >> \"\(output.path)\"; printf DONE; exec /bin/cat'"
        let view = TerminalRuntime.SurfaceView(app, baseConfig: config)
        defer { view.releaseSession() }
        let core = try #require(view.surfaceModel)
        func wait(_ marker: String) async throws {
            try await NativeTestWait.until("raw PTY reports \(marker)", timeout: .seconds(5), polling: .milliseconds(5),
                diagnostics: { NativeTestWait.surfaceState(core, view: view) }, { core.readContents(viewport: false).contains(marker) })
        }
        try await wait("FIRST")
        #expect(core.perform(.toggleReadonly))
        core.sendText("ignored")
        #expect(core.perform(.toggleReadonly))
        core.sendText("S\r")
        try await wait("NEXT")
        core.sendText(payload)
        core.sendText("E\n")
        try await wait("DONE")
        #expect(try Data(contentsOf: output) == expected)
    }

    @Test func staleScrollWrapperCannotResizeOrDetachMovedSurface() throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        let view = view(app)
        let core = try #require(view.surfaceModel)
        let source = SurfaceScrollView(contentSize: NSSize(width: 300, height: 200), surfaceView: view)
        source.frame.size = NSSize(width: 300, height: 200)
        source.layout()
        let destination = SurfaceScrollView(contentSize: NSSize(width: 650, height: 450), surfaceView: view)
        destination.frame.size = NSSize(width: 650, height: 450)
        destination.layout()
        let parent = view.superview
        let frame = view.frame
        let size = core.size
        source.frame.size = NSSize(width: 100, height: 100)
        source.layout()
        source.dismantle()
        source.dismantle()
        #expect(view.superview === parent)
        #expect(view.frame == frame)
        #expect(core.size == size)
        #expect(view.surfaceModel === core)
        destination.dismantle()
        #expect(view.superview == nil)
        #expect(view.surfaceModel === core)
        let restored = SurfaceScrollView(contentSize: frame.size, surfaceView: view)
        #expect(view.superview != nil)
        #expect(view.surfaceModel === core)
        restored.dismantle()
    }

    @Test func callbackContextOutlivesReleasedViewWithoutRetainingIt() async throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        var view: TerminalRuntime.SurfaceView? = view(app)
        weak let weakView = view
        var core: TerminalRuntime.Surface? = try #require(view?.surfaceModel)
        weak let context = core?.callbackContext
        let userdata = Unmanaged.passUnretained(try #require(context)).toOpaque()
        view = nil
        await drainMainQueue()
        #expect(weakView == nil)
        #expect(context != nil)
        #expect(context?.view == nil)
        // A late core callback sees an empty context, never a deallocated NSView.
        TerminalRuntime.App.closeSurface(userdata)
        #expect(!TerminalRuntime.App.paste(userdata, location: Clipboard.standard))
        let target = ApplicationActionTarget(tag: TargetTag.surface,
                                     target: ActionDestination(surface: try #require(core).unsafeCValue),
                                     surface_userdata: userdata)
        "late title".withCString { title in
            _ = TerminalRuntime.App.action(app, target: target,
                                   action: .init(tag: ActionKind.setTitle,
                                                 action: .init(set_title: .init(title: title))))
        }
        #expect(context?.titleStorage == Data("late title".utf8))
        core = nil
        await drainMainQueue()
        #expect(context == nil)
    }

    @Test func closingJoinsTheWriterDuringAPartialOneMiBPaste() async throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        var config = TerminalRuntime.SurfaceConfiguration()
        config.command = #"/bin/sh -c 'stty raw -echo; printf READY; /bin/dd bs=1 count=1 >/dev/null 2>&1; printf RECEIVED; exec /bin/sleep 30'"#
        let pane = TerminalRuntime.SurfaceView(app, baseConfig: config)
        var handle = pane.surfaceModel
        let core = try #require(handle?.callbackContext)
        pane.releaseSession()
        func wait(_ marker: String) async throws {
            try await NativeTestWait.until("PTY reports \(marker)", timeout: .seconds(5), polling: .milliseconds(5),
                diagnostics: { "waiting for \(marker)" }, { handle?.readContents(viewport: false).contains(marker) == true })
        }
        try await wait("READY")
        handle?.sendText(String(repeating: "p", count: 1024 * 1024))
        try await wait("RECEIVED")
        let start = ContinuousClock.now
        handle = nil
        #expect(start.duration(to: .now) < .seconds(2))
        #expect(core.workers == nil && core.host.pointee.io == nil)
    }

    @Test func closingReleasesAnIOResizeBlockedOnTheRenderMailbox() async throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        var captured: PaneMailbox?
        app.onTerminalGridForTesting = { captured = $0.renderMailbox }
        let pane = view(app)
        var core = pane.surfaceModel
        let context = try #require(core?.callbackContext)
        let mailbox = try #require(captured)
        defer { mailbox.close() }
        // Detach the view while the real PTY and its control worker remain live.
        pane.releaseSession()
        try await NativeTestWait.until("PTY running with an empty render mailbox", timeout: .seconds(5), polling: .milliseconds(5),
            diagnostics: { "pending=\(mailbox.pending)" }, { context.pty.foregroundPID != nil && mailbox.pending == 0 })
        context.workers?.renderer.stopAndJoin()
        // Leave one slot for the main-thread geometry message. Its coalesced IO
        // resize subsequently blocks until the session closes the mailbox.
        let fallback = DispatchWorkItem { mailbox.close() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 4, execute: fallback)
        defer { fallback.cancel() }
        for _ in mailbox.pending..<(SessionMailbox.capacity - 1) {
            context.postRenderer(.focus(true))
        }
        core?.setSize(width: 911, height: 433)
        try await NativeTestWait.until("IO resize blocked on render capacity", timeout: .seconds(2), polling: .milliseconds(5),
            diagnostics: { "pending=\(mailbox.pending) waiters=\(mailbox.waiting)" }, { mailbox.waiting == 1 })
        let start = ContinuousClock.now
        core = nil
        #expect(start.duration(to: .now) < .seconds(2))
        #expect(context.host.pointee.io == nil && mailbox.waiting == 0)
    }

    @Test func releaseIsIdempotentAndCannotReattach() throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        let view = view(app)
        let core = try #require(view.surfaceModel)
        let window = window()
        defer { window.close() }
        window.contentView = view
        view.releaseSession()
        view.releaseSession()
        view.removeFromSuperview()
        window.contentView = view
        guard case .released = view.session.state else {
            Issue.record("Window attachment resurrected the released session")
            return
        }
        #expect(view.surfaceModel == nil)
        #expect(core.callbackContext.view == nil)
        #expect(!view.isMonitoringEvents)
    }

    @Test func refusedIOStartReleasesPreparedSessionAndAllowsRetry() throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        var failed: TerminalRuntime.SurfaceCallbackContext?
        weak var io: SessionWorker?
        weak var renderer: TerminalRenderWorker?
        app.onPreparedSessionForTesting = { context in
            failed = context
            io = context.workers?.io
            renderer = context.workers?.renderer
            // Render starts normally. The following IO start will return false.
            io?.stopAndJoin()
        }
        let rejected = view(app)
        app.onPreparedSessionForTesting = nil
        #expect(rejected.surfaceModel == nil)
        let context = try #require(failed)
        #expect(context.host.pointee.io == nil && context.fontPlan == nil && context.host.pointee.pane_font.key == nil)
        #expect(context.host.pointee.io == nil)
        #expect(io == nil && renderer == nil)
        let resolved = app.withSession(context.status.pointee.session_id) { _ in
            Issue.record("Failed session remained registered")
        }
        #expect(!resolved)
        let retry = view(app)
        #expect(retry.surfaceModel?.callbackContext.status.pointee.initial_session == true)
    }

    @Test func inheritedFontFailureLeavesWindowMetricsAndFirstSessionAvailable() async throws {
        let config = try TemporaryConfig("window-width = 52\nwindow-height = 14")
        let app = TerminalRuntime.App(configPath: config.temporaryFile.path)
        var failed: TerminalRuntime.SurfaceCallbackContext?
        app.onPreparedSessionForTesting = { context in
            failed = context
            context.refuseFontChangeForTesting = true
        }
        let rejected = view(app, fontSize: 22)
        app.onPreparedSessionForTesting = nil
        await drainMainQueue()
        #expect(rejected.surfaceModel == nil && rejected.initialSize == nil)
        #expect(rejected.cellSize == .zero && app.initialWindowContentSize == nil)
        let context = try #require(failed)
        #expect(!context.status.pointee.core_started && context.host.pointee.io == nil)

        let retry = view(app, fontSize: 22)
        let active = try #require(retry.surfaceModel?.callbackContext)
        await drainMainQueue()
        #expect(active.status.pointee.initial_session && active.status.pointee.core_started)
        let layout = active.status.pointee.layout
        let cell = layout.geometry.cell
        #expect(retry.cellSize == retry.convertFromBacking(NSSize(width: Double(cell.width), height: Double(cell.height))))
        let actual = try #require(layout.initialWindowSize)
        #expect(retry.initialSize == NSSize(width: Double(actual.width), height: Double(actual.height)))
        #expect(app.initialWindowContentSize != nil && app.initialWindowContentSize != retry.initialSize)
    }

    @Test func terminalEngineRollsBackBeforeRendererAttachmentAndCanRetry() throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        var failed: TerminalRuntime.SurfaceCallbackContext?
        app.onTerminalEngineForTesting = { context in
            failed = context
            #expect(context.host.pointee.io != nil)
            #expect(context.presentation.drawing == nil)
            // A queue is single-use. Occupying it makes the real allocation step reject this engine.
            #expect(context.workers?.io.prepareMailbox(messageSize: 1) == true)
        }
        let rejected = view(app)
        #expect(rejected.surfaceModel == nil)
        let context = try #require(failed)
        #expect(context.workers == nil && context.host.pointee.io == nil && context.fontPlan == nil && context.host.pointee.pane_font.key == nil)
        #expect(context.host.pointee.io == nil && context.keys.bindings == nil)
        app.onTerminalEngineForTesting = nil
        let retry = view(app)
        #expect(retry.surfaceModel?.callbackContext.status.pointee.core_started == true)
    }

    @Test func nativeWorkersReleaseIfPreparationFailsBeforeCoreAdoption() throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        let view = view(app)
        let partial = TerminalRuntime.SurfaceCallbackContext(view: view, pty: SessionPTY())
        var input: SessionInput? = SessionInput()
        weak let captured = input
        try #require(partial.prepareWorkers(io: SessionWorker(input: input)))
        input = nil
        #expect(captured != nil)
        weak let io = partial.workers?.io
        weak let renderer = partial.workers?.renderer
        #expect(partial.workers?.io.prepareMailbox(messageSize: .max) == false)
        #expect(partial.workers != nil)
        partial.closeResources()
        #expect(captured == nil && io == nil && renderer == nil)
        #expect(partial.workers == nil)
    }

    @Test func titleRequestsHonorReadOnlyAndCurrentPolicyAtDelivery() throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        let pane = view(app)
        let context = TerminalRuntime.SurfaceCallbackContext(view: pane, pty: SessionPTY())
        let worker = try #require(SessionWorker(messageSize: SessionIOCommands.stride))
        let mailbox = try #require(worker.mailbox)
        try #require(context.prepareWorkers(io: worker))
        defer { context.closeResources() }
        "secret".withCString { context.storeTitle($0, count: 6) }
        context.status.pointee.policy.title_report = false
        context.reportTitle()
        #expect(mailbox.pending == 0)
        context.status.pointee.policy.title_report = true
        context.status.pointee.read_only = true
        context.reportTitle()
        #expect(mailbox.pending == 0)
        context.status.pointee.read_only = false
        context.reportTitle()
        #expect(mailbox.pending == 1)
        var command = SessionIOCommand()
        #expect(mailbox.take(into: &command, limit: 1) == 1)
        #expect(command.kind == SessionIOOperation.writeSmall)
    }

    @Test func initializedGridCanRollBackBeforeBindingParserAndIO() throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        weak var gridStorage: TerminalRuntime.TerminalStorage?
        app.onTerminalGridForTesting = { storage in
            gridStorage = storage
            storage.closeGrid()
        }
        let rejected = view(app)
        #expect(rejected.surfaceModel == nil && gridStorage == nil)
        app.onTerminalGridForTesting = nil
        let retry = view(app)
        #expect(retry.surfaceModel?.callbackContext.host.pointee.io != nil)
    }

    @Test func lastBackgroundOwnerClosesActiveSearchAndReleasesCoreOnMain() async throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        let view = view(app)
        let context = try #require(view.surfaceModel?.callbackContext)
        let id = context.status.pointee.session_id
        let retained = try #require(view.surfaceModel.map(Unmanaged.passRetained))
        #expect(retained.takeUnretainedValue().search("active"))
        #expect(context.search != nil)
        view.releaseSession()
        #expect(context.host.pointee.io != nil)
        await Task.detached { retained.release() }.value
        try await NativeTestWait.until("background session teardown", timeout: .seconds(5), polling: .milliseconds(5), diagnostics: {
            "session=\(id) core=\(String(describing: context.host.pointee.io))"
        }, { context.host.pointee.io == nil })
        #expect(context.keys.bindings == nil)
        #expect(context.host.pointee.io == nil && context.fontPlan == nil && context.host.pointee.pane_font.key == nil)
        let resolved = app.withSession(id) { _ in Issue.record("Released session was still registered") }
        #expect(!resolved)
        context.closeResources()
    }

    @Test func creationUsesOwningAppConfiguration() throws {
        let config = try TemporaryConfig("background-opacity = 0.43\nwindow-title-font-family = Session Font")
        let app = TerminalRuntime.App(configPath: config.temporaryFile.path)
        let view = view(app)
        #expect(view.derivedConfig.backgroundOpacity == 0.43)
        #expect(view.derivedConfig.windowTitleFontFamily == "Session Font")
    }

    @Test func pointerChangesLeaveScrollAppearanceAndSizeUntouched() async throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        let view = view(app)
        let wrapper = SurfaceScrollView(contentSize: NSSize(width: 600, height: 400), surfaceView: view)
        defer { wrapper.dismantle() }
        wrapper.frame.size = NSSize(width: 600, height: 400)
        wrapper.layout()
        let scroll = try #require(wrapper.subviews.first as? NSScrollView)
        let appearanceUpdates = wrapper.appearanceUpdates
        let sizeRequests = view.sizeRequests
        for style: CursorStyle in [.link, .crosshair, .horizontalText, .default] {
            view.setCursorShape(style)
            let deadline = ContinuousClock.now + .seconds(2)
            while scroll.documentCursor != style.cursor {
                try #require(ContinuousClock.now < deadline, "Pointer observation did not update the cursor")
                await Task.yield()
            }
        }
        #expect(wrapper.appearanceUpdates == appearanceUpdates)
        #expect(view.sizeRequests == sizeRequests)
        // Font callbacks must refresh metrics even without a layout or pixel
        // size change, and without reapplying the scrollbar appearance.
        let core = try #require(view.surfaceModel)
        #expect(core.changeFontSize(by: 2))
        let deadline = ContinuousClock.now + .seconds(2)
        while view.surfaceSize != core.size {
            try #require(ContinuousClock.now < deadline, "Font metrics did not publish without a resize")
            await Task.yield()
        }
        #expect(wrapper.appearanceUpdates == appearanceUpdates)
        #expect(view.sizeRequests == sizeRequests)
        wrapper.updateTrackingAreas()
        let areas = wrapper.trackingAreas
        wrapper.updateTrackingAreas()
        #expect(wrapper.trackingAreas == areas)
    }

    @Test func repeatedPixelSizesCoalesceAndFontMetricsStillPublish() async throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        let view = view(app)
        let core = try #require(view.surfaceModel)
        let size = CGSize(width: 600, height: 400)
        view.sizeDidChange(size)
        let requests = view.sizeRequests
        for _ in 0..<100 { view.sizeDidChange(size) }
        #expect(view.sizeRequests == requests)
        view.sizeDidChange(CGSize(width: 610, height: 410))
        view.sizeDidChange(CGSize(width: 620, height: 420))
        await drainMainQueue()
        #expect(view.surfaceSize == core.size)
        let previous = core.size
        #expect(core.perform(action: "increase_font_size:2"))
        view.sizeDidChange(CGSize(width: 620, height: 420))
        await drainMainQueue()
        #expect(view.sizeRequests == requests + 2)
        #expect(view.surfaceSize == core.size)
        #expect(core.size != previous)
        view.viewDidChangeBackingProperties()
        #expect(view.sizeRequests == requests + 3)
        // A queued publication cannot restore presentation state after release.
        view.sizeDidChange(CGSize(width: 630, height: 430))
        view.releaseSession()
        let released = view.surfaceSize
        await drainMainQueue()
        #expect(view.surfaceSize == released)
    }

    @Test func scaledPaddingUsesWholeCellsAndTheConfiguredVerticalLimit() {
        var layout = PaneLayout()
        layout.open(scale: 1, defaults: .init())
        layout.geometry.screen = .init(width: 1090, height: 1070)
        layout.geometry.cell = .init(width: 20, height: 40)
        layout.balance = 1
        layout.layoutPadding()
        #expect(layout.geometry.padding.top == 10)
        #expect(layout.geometry.padding.bottom == 20)
        #expect(layout.grid.columns == 54 && layout.grid.rows == 26)
        layout.balance = 2
        layout.layoutPadding()
        #expect(layout.geometry.padding.top == 15 && layout.geometry.padding.bottom == 15)
        layout.geometry.screen = .init(width: 0, height: 0)
        layout.layoutPadding()
        #expect(layout.geometry.padding.top == 0 && layout.grid.columns == 1 && layout.grid.rows == 1)
        layout.balance = 0
        layout.explicit_padding = .init(top: 4, bottom: 3, right: 5, left: 7)
        layout.scale_x = 1.5
        layout.scale_y = 2
        layout.layoutPadding()
        #expect(layout.geometry.padding.left == 10 && layout.geometry.padding.right == 7)
        #expect(layout.geometry.padding.top == 8 && layout.geometry.padding.bottom == 6)
    }

    @Test func rejectedReloadPreservesFontAndInputPolicyUntilRetry() throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        let pane = view(app)
        defer { pane.releaseSession() }
        let surface = try #require(pane.surfaceModel)
        let context = surface.callbackContext
        let key = context.host.pointee.pane_font.key
        let points = context.status.pointee.layout.font.points
        let boundaries = context.inputPolicy.wordCharacters
        let count = app.fontRegistry.count
        let config = try TemporaryConfig("title = New Title\nfont-size = 21\ndesktop-notifications = false\nselection-word-chars = abc")
        let replacement = TerminalRuntime.Config(at: config.temporaryFile.path)
        context.refuseFontChangeForTesting = true
        #expect(!surface.updateConfig(replacement))
        #expect(context.host.pointee.pane_font.key == key)
        #expect(context.status.pointee.layout.font.points == points)
        #expect(context.inputPolicy.wordCharacters == boundaries)
        #expect(!context.inputPolicy.hasTitle && context.inputPolicy.desktopNotifications)
        #expect(app.fontRegistry.count == count)

        context.refuseFontChangeForTesting = false
        #expect(surface.updateConfig(replacement))
        #expect(context.status.pointee.layout.font.points == 21)
        #expect(context.inputPolicy.hasTitle && !context.inputPolicy.desktopNotifications)
        #expect(context.inputPolicy.wordCharacters.contains(97))
        #expect(context.wordCharacters.length == context.inputPolicy.wordCharacters.count * MemoryLayout<UInt32>.stride)
    }

    @Test func closedRenderMailboxReturnsTheUnadoptedFontLease() throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        let pane = view(app)
        defer { pane.releaseSession() }
        let surface = try #require(pane.surfaceModel)
        let context = surface.callbackContext
        let mailbox = try #require(context.sessionGrid?.mailbox)
        context.workers?.renderer.stopAndJoin()
        mailbox.close()
        let key = context.host.pointee.pane_font.key
        let count = app.fontRegistry.count
        #expect(!surface.changeFontSize(by: 4))
        #expect(context.host.pointee.pane_font.key == key)
        #expect(app.fontRegistry.count == count)
    }

    @Test func manualFontReloadAndResetUseTheCurrentGeneration() throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        let view = view(app)
        let surface = try #require(view.surfaceModel)
        let config = try TemporaryConfig("font-size = 21\nwindow-padding-x = 2\nwindow-padding-y = 3")
        let generation = TerminalRuntime.Config(at: config.temporaryFile.path)
        let original = surface.callbackContext.status.pointee.layout.font.points
        #expect(surface.changeFontSize(by: 4))
        #expect(surface.updateConfig(generation))
        #expect(surface.callbackContext.status.pointee.layout.font.points == original + 4)
        #expect(surface.perform(.resetFontSize))
        #expect(surface.callbackContext.status.pointee.layout.font.points == 21)
        surface.setContentScale(x: 1.5, y: 2)
        let layout = surface.callbackContext.status.pointee.layout
        #expect(layout.font.xdpi == 108 && layout.font.ydpi == 144)
        #expect(layout.font.points == 21)
        #expect(!surface.changeFontSize(by: .nan))
        #expect(surface.size.cellPixels.width > 0 && surface.size.cellPixels.height > 0)
    }

    private func drainMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}
