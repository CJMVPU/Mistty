import Cocoa
import GhosttyKit
import Metal
import Synchronization

extension Ghostty {
    /// Owns one core terminal handle and exposes native terminal operations.
    /// The AppKit SurfaceView's lifecycle owns this resource; its SurfaceState
    /// contains presentation values and does not extend the handle's lifetime.
    final class Surface: CompositorSurface {
        /// A surface is sendable because it is just a reference type. Using the surface in parameters
        /// may be unsafe but the value itself is safe to send across threads.
        nonisolated(unsafe) private let surface: ghostty_surface_t

        /// The core app must outlive every surface, including handles retained
        /// briefly by queued work after a window or controller has closed.
        let app: Ghostty.App
        let callbackContext: SurfaceCallbackContext
        nonisolated let compositorLatency: Float
        // The trace writer is created once for the lifetime of the core renderer.
        nonisolated let compositorTracing: Bool
        private let frameTrace: TerminalFrameTrace?
        private let paneReader: PaneReader
        @MainActor private var wheel = TerminalWheel()
        @MainActor private var preedit: TerminalPreedit?
        private let snapshots = TerminalSnapshotRenderer()
        private let requestedCompositor = Mutex<WindowCompositorSignal?>(nil)
        private let compositorGate = NSLock()
        nonisolated(unsafe) private var activeCompositor: WindowCompositorSignal?

        /// Read the underlying C value for this surface. This is unsafe because the value will be
        /// freed when the Surface class is deinitialized.
        var unsafeCValue: ghostty_surface_t {
            surface
        }

        /// Initialize from the C structure.
        @MainActor init(cSurface: ghostty_surface_t, app: Ghostty.App, callbackContext: SurfaceCallbackContext) {
            self.surface = cSurface
            let info = callbackContext.presentation.current
            compositorLatency = info.latency
            compositorTracing = info.tracing
            frameTrace = callbackContext.presentation.trace.withLock { $0 }
            paneReader = callbackContext.presentation.reader.withLock { $0! }
            self.app = app
            self.callbackContext = callbackContext
            callbackContext.surface = self
        }

        @MainActor func publishMetrics(defaultWindowSize: ghostty_pixel_size_s? = nil) {
            guard let view = callbackContext.view else { return }
            let layout = callbackContext.status.pointee.layout
            if let pixels = layout.initialWindowSize {
                view.initialSize = NSSize(width: Double(pixels.width), height: Double(pixels.height))
                if app.initialWindowContentSize == nil {
                    let initial = defaultWindowSize ?? pixels
                    app.initialWindowContentSize = NSSize(width: Double(initial.width), height: Double(initial.height))
                }
            }
            let cell = layout.geometry.cell
            let backing = NSSize(width: Double(cell.width), height: Double(cell.height))
            DispatchQueue.main.async { [weak view] in
                guard let view else { return }
                view.cellSize = view.convertFromBacking(backing)
            }
        }

        deinit {
            // All callbacks and worker joins require the app and callback host to stay
            // alive until the synchronous main-actor close has returned.
            let app = self.app
            let context = callbackContext
            let close = { @MainActor @Sendable in
                app.removeSession(context)
                withExtendedLifetime(app) { context.closeResources() }
            }
            if Thread.isMainThread {
                MainActor.assumeIsolated(close)
            } else {
                Task { @MainActor in close() }
            }
        }

        /// Main only publishes ownership; GPU waits are confined to workers.
        nonisolated func requestCompositor(_ sink: WindowCompositorSignal) {
            requestedCompositor.withLock { $0 = sink }
        }

        nonisolated func removeCompositor(_ sink: WindowCompositorSignal) {
            requestedCompositor.withLock { if $0 === sink { $0 = nil } }
        }

        nonisolated func ownsCompositor(_ sink: WindowCompositorSignal) -> Bool {
            requestedCompositor.withLock { $0 === sink }
        }

        /// Only compositor workers enter this gate. A moving pane skips a tick
        /// while its previous worker finishes, rather than blocking another window.
        nonisolated func withCompositor<T>(_ sink: WindowCompositorSignal, _ body: () throws -> T) rethrows -> T? {
            guard compositorGate.try() else { return nil }
            defer { compositorGate.unlock() }
            guard ownsCompositor(sink) else { return nil }
            if activeCompositor !== sink {
                callbackContext.presentation.attach(sink)
                activeCompositor = sink
            }
            return try body()
        }

        nonisolated func retireCompositor(_ sink: WindowCompositorSignal) {
            compositorGate.lock()
            defer { compositorGate.unlock() }
            // A newer window may already have installed its sink.
            guard activeCompositor === sink, !ownsCompositor(sink) else { return }
            callbackContext.presentation.attach(nil)
            activeCompositor = nil
        }

        nonisolated var compositorInfo: CompositorSurfaceInfo {
            callbackContext.presentation.current.pane
        }

        nonisolated func renderCompositor(texture: any MTLTexture, queue: any MTL4CommandQueue, rect: CGRect, clip: CGRect, frame: CompositorFrame) -> CompositorResult {
            withExtendedLifetime(self) {
                paneDrawing.draw(texture: texture, queue: queue, rect: rect, clip: clip, generation: callbackContext.presentation.generation, frame: frame)
            }
        }

        nonisolated func traceCompositor(stage: UInt32, sequence: UInt64, time: Double, prediction: Double = 0) {
            frameTrace?.window(stage: stage, sequence: sequence, time: time, prediction: prediction)
        }

        /// Stop native delivery before the view disappears, while outstanding
        /// operations may still retain the core handle and callback context.
        @MainActor func detachView() {
            callbackContext.view = nil
            setFocus(false)
            setVisible(false)
        }

        @MainActor @discardableResult
        func updateConfig(_ source: Ghostty.Config) -> Bool {
            let effective = source.applyingAppearance(dark: callbackContext.status.pointee.dark).frozen()
            let context = callbackContext
            return effective.withSessionSource { config, defaults, _, plan in
                guard let channel = context.sessionGrid, let style = PaneStyleUpdate(config) else { return false }
                let configuration = SessionIOConfiguration(defaults, dark: context.status.pointee.dark)
                guard context.zoom(command: .reload, amount: 0, defaults: defaults.layout, plan: plan),
                      channel.mailbox.push(.style(style)) else { return false }
                context.wakeRenderer()
                guard context.workers?.io.enqueueConfiguration(configuration) == true else { return false }
                context.selectionPolicy = effective.selectionPolicy
                context.status.pointee.policy = defaults.policy
                context.keys.bindings = effective.keyBindings
                endSequence(flush: false)
                _ = deactivateTables(all: true)
                context.exitThreshold = effective.abnormalCommandExitRuntime
                context.waitAfterCommand = defaults.wait_after_command
                let snapshot = effective.snapshot
                if let title = snapshot.title {
                    title.withCString { context.storeTitle($0, count: strlen($0)) }
                    context.view?.setTitle(title)
                }
                context.view?.acceptConfiguration(.init(snapshot))
                if context.pointer.overLink {
                    _ = context.routePointer(.keyboard, mods: context.pointer.mods)
                }
                return true
            } ?? false
        }

        enum Command: String {
            case toggleFullscreen = "toggle_fullscreen"
            case copy = "copy_to_clipboard"
            case paste = "paste_from_clipboard"
            case pasteSelection = "paste_from_selection"
            case selectAll = "select_all"
            case startSearch = "start_search"
            case searchSelection = "search_selection"
            case scrollToSelection = "scroll_to_selection"
            case toggleReadonly = "toggle_readonly"
            case reset
            case resetFontSize = "reset_font_size"
        }

        @MainActor @discardableResult
        func perform(_ command: Command) -> Bool {
            switch command {
            case .toggleFullscreen: return false // Window size is fixed for the app session.
            case .copy: return callbackContext.copySelection(.mixed)
            case .paste: return Ghostty.App.paste(callbackContext, location: GHOSTTY_CLIPBOARD_STANDARD)
            case .pasteSelection: return Ghostty.App.paste(callbackContext, location: GHOSTTY_CLIPBOARD_SELECTION)
            case .selectAll: return callbackContext.selectAll()
            case .reset: return callbackContext.resetTerminal()
            case .startSearch:
                callbackContext.view?.receiveStartSearch(.init(needle: ""))
            case .searchSelection:
                guard let text = selection?.text else { return false }
                callbackContext.view?.receiveStartSearch(.init(needle: text))
            case .scrollToSelection:
                return callbackContext.withGrid { grid in
                    let view = grid.textView()
                    guard let start = SurfaceTextRead(view: view).bounds(.selection)?.start else { return false }
                    view.images_dirty.pointee = true
                    view.grid.navigate(.pin, amount: 0, target: start, reader: view.pages.reader)
                    return true
                }
            case .toggleReadonly:
                callbackContext.status.pointee.read_only.toggle()
                callbackContext.view?.setReadonly(callbackContext.status.pointee.read_only)
            case .resetFontSize:
                return callbackContext.zoom(command: .reset, amount: 0)
            }
            return true
        }

        @MainActor @discardableResult
        func changeFontSize(by delta: Float) -> Bool {
            callbackContext.zoom(command: .relative, amount: delta)
        }

        @MainActor @discardableResult
        func scroll(toRow row: Int) -> Bool {
            guard row >= 0 else { return false }
            return callbackContext.withGrid { grid in
                let view = grid.textView()
                view.images_dirty.pointee = true
                view.grid.navigate(.absolute, amount: UInt(row), target: nil, reader: view.pages.reader)
                return true
            }
        }

        @MainActor var tabConfiguration: SurfaceConfiguration {
            SurfaceConfiguration(inheriting: self, context: GHOSTTY_SURFACE_CONTEXT_TAB, policy: app.config.snapshot.inheritance)
        }

        @MainActor var windowConfiguration: SurfaceConfiguration {
            SurfaceConfiguration(inheriting: self, context: GHOSTTY_SURFACE_CONTEXT_WINDOW, policy: app.config.snapshot.inheritance)
        }

        @MainActor var splitConfiguration: SurfaceConfiguration {
            SurfaceConfiguration(inheriting: self, context: GHOSTTY_SURFACE_CONTEXT_SPLIT, policy: app.config.snapshot.inheritance)
        }

        @MainActor func requestClose() {
            guard let view = callbackContext.view else { return }
            view.windowRegistry.owner(of: view)?.closeSurface(view, withConfirmation: needsQuitConfirmation)
        }
        @MainActor func setPasswordInput(_ password: Bool) {
            let changed = callbackContext.withGrid { grid in
                guard grid.state.pointee.password_input != password else { return false }
                grid.state.pointee.password_input = password
                return true
            }
            if changed && app.config.autoSecureInput { callbackContext.view?.passwordInput = password }
        }

        @MainActor func setFocus(_ focused: Bool) {
            if focused { app.lastFocusedSurface = self }
            let status = callbackContext.status
            guard status.pointee.focused != focused else { return }
            status.pointee.focused = focused
            callbackContext.postRenderer(.focus(focused))
            if !focused { releasePressedKeys() }
            callbackContext.wakeRenderer()
            callbackContext.showPointer()
            withInput { input in
                input.setFocused(focused)
                return false
            }
            callbackContext.workers?.io.enqueueReport(.focus(focused))
        }

        @MainActor func setVisible(_ visible: Bool) {
            let status = callbackContext.status
            guard status.pointee.visible != visible else { return }
            status.pointee.visible = visible
            callbackContext.searchSignal?.setVisible(visible)
            var report = false
            withInput { input in
                report = input.setVisible(visible)
                return false
            }
            if report { callbackContext.workers?.io.enqueueReport(.visibility(visible)) }
            callbackContext.postRenderer(.visible(visible))
            callbackContext.wakeRenderer()
        }
        @MainActor func setSize(width: UInt32, height: UInt32) {
            callbackContext.resize(width: width, height: height)
        }
        struct Size: Equatable, Sendable {
            let columns: UInt16
            let rows: UInt16
            let pixels: CGSize
            let cellPixels: CGSize
        }
        @MainActor var size: Size {
            let layout = callbackContext.status.pointee.layout
            let geometry = layout.geometry
            let grid = layout.grid
            return Size(columns: grid.columns, rows: grid.rows,
                        pixels: CGSize(width: Int(geometry.screen.width), height: Int(geometry.screen.height)),
                        cellPixels: CGSize(width: Int(geometry.cell.width), height: Int(geometry.cell.height)))
        }
        @MainActor func setContentScale(x: Double, y: Double) {
            callbackContext.scale(x: x, y: y)
        }
        @MainActor func setColorScheme(dark: Bool) {
            guard callbackContext.status.pointee.dark != dark else { return }
            callbackContext.status.pointee.dark = dark
            app.applyTheme(surface: self)
            callbackContext.workers?.io.enqueueReport(.appearance)
        }
        @MainActor private var pressureStage: UInt32 = 0
        @MainActor func sendPressure(stage: UInt32, pressure: Double) {
            guard stage <= 2, stage != pressureStage else { return }
            pressureStage = stage
            if stage == 2 && callbackContext.status.pointee.pressed_buttons & (1 << GHOSTTY_MOUSE_LEFT.rawValue) != 0 {
                _ = callbackContext.advanceGesture(.pressure)
                callbackContext.updateSelectionScroll()
            }
        }
        @MainActor func setPreedit(_ text: String?) {
            preedit = text.flatMap { TerminalPreedit($0) }
            withInput { input in
                input.publish(marked: preedit, hasText: text?.isEmpty == false)
                return true
            }
        }
        @MainActor var hasSelection: Bool { textRead(nil).hasSelection }
        @MainActor var imePoint: NSRect { compositionPoint(atUTF16Offset: nil) }

        @MainActor func compositionPoint(atUTF16Offset offset: Int?, insertion: Bool = false) -> NSRect {
            var result = NSRect.zero
            withInput { input in
                result = TerminalPreedit.rect(input.composition, text: preedit, offset: offset, insertion: insertion)
                return false
            }
            return result
        }

        typealias TextSnapshot = SurfaceTextRead.Snapshot

        private struct TextRequest {
            var hasSelection = false
            var snapshot: TextSnapshot?
        }

        @MainActor private func textRead(_ kind: SurfaceTextRead.Kind?) -> TextRequest {
            var request = TextRequest()
            callbackContext.withGrid { grid in
                request.hasSelection = grid.activeStorage.selection.pointee.start != nil
                if let kind {
                    let view = callbackContext.pointerTarget(grid).host.view
                    request.snapshot = SurfaceTextRead(view: view).snapshot(kind)
                }
                return false
            }
            return request
        }

        typealias AccessibilitySnapshot = SurfaceAccessibility.Snapshot
        @MainActor private let accessibility = SurfaceAccessibility()

        #if CGHOSTTY_TESTING
        @MainActor private(set) var accessibilityCaptureCount = 0
        #endif

        @MainActor func readAccessibility() -> AccessibilitySnapshot? {
            callbackContext.withGrid(demand: true) { grid in
                accessibility.update(SurfaceTextRead(view: grid.textView()))
                return false
            }
            #if CGHOSTTY_TESTING
            accessibilityCaptureCount = accessibility.captureCount
            #endif
            return accessibility.snapshot
        }

        /// The normal input caret has no terminal selection. Avoid serializing
        /// history just to report NSNotFound while output continues to change.
        @MainActor var inputSelectedRange: NSRange {
            guard hasSelection else { return NSRange(location: NSNotFound, length: 0) }
            return inputText?.selectedRange ?? NSRange(location: NSNotFound, length: 0)
        }

        /// Input uses document-relative UTF-16 ranges from the same snapshot.
        @MainActor var inputText: InputText? {
            guard let snapshot = readAccessibility() else { return nil }
            return InputText(document: snapshot.cocoaText, selectedRanges: snapshot.selectedRanges)
        }

        @MainActor var renderRevision: UInt64 { callbackContext.presentation.presentedRevision }

        /// Selected resources owned by the renderer, not total process memory.
        /// Multiple surfaces can share gridID and the CPU buffers it identifies.
        typealias RendererResources = TerminalRendererResources
        typealias ImageResources = TerminalImageResources

        nonisolated func rendererResources() -> RendererResources {
            defer { withExtendedLifetime(self) {} }
            var sample = RendererResources()
            paneReader.withStorage { sample = $0.resources() }
            sample.gpuQueueCount = snapshots.queueCount
            (sample.gpuSubmittedResidencyBytes, sample.gpuSubmittedResidencyPeakBytes) = callbackContext.presentation.residency
            return sample
        }

        nonisolated func imageResources() -> ImageResources {
            let channel = paneReader.cycle.channel
            return withExtendedLifetime(self) {
                channel.read(demand: true) { ImageResources(channel: channel) }
            }
        }

        nonisolated private var paneDrawing: TerminalPaneDrawing {
            .init(reader: paneReader, presentation: callbackContext.presentation, trace: frameTrace)
        }

        nonisolated func copySnapshot(maxDimension: Int = 0) -> CGImage? {
            guard let limit = UInt32(exactly: maxDimension) else { return nil }
            compositorGate.lock()
            defer { compositorGate.unlock() }
            return withExtendedLifetime(self) { paneDrawing.snapshot(using: snapshots, limit: limit) }
        }

        nonisolated func snapshotPNG(maxDimension: Int = 256) -> Data? {
            autoreleasepool {
                copySnapshot(maxDimension: maxDimension).flatMap(TerminalSnapshotRenderer.png)
            }
        }

        @MainActor var selection: TextSnapshot? { textRead(.selection).snapshot }
        @MainActor var quickLookWord: TextSnapshot? { textRead(.word).snapshot }
        @MainActor func readContents(viewport: Bool) -> String {
            textRead(viewport ? .viewport : .screen).snapshot?.text ?? ""
        }
        @MainActor var font: CTFont? {
            callbackContext.presentation.font(scale: CGFloat(callbackContext.status.pointee.layout.scale_y))
        }

        enum SearchDirection {
            case next
            case previous
        }

        /// The core copies query bytes before returning; no C pointer escapes.
        /// Empty text clears matches while the native search UI stays open.
        @MainActor @discardableResult
        func search(_ query: String) -> Bool {
            query.withCString { callbackContext.applySearch(.query, text: $0, count: query.utf8.count) == .performed }
        }

        /// Also notifies native UI to close even when no search is active.
        @MainActor @discardableResult
        func endSearch() -> Bool {
            callbackContext.applySearch(.dismiss) == .performed
        }

        @MainActor @discardableResult
        func navigateSearch(_ direction: SearchDirection) -> Bool {
            callbackContext.applySearch(direction == .next ? .next : .previous) == .performed
        }

        @MainActor
        var needsQuitConfirmation: Bool {
            let status = callbackContext.status.pointee
            return sessionShouldConfirm(status.read_only, status.child_exited || status.faulted,
                                        status.policy.confirm_always, status.policy.confirm_away_from_prompt) {
                callbackContext.cursorAtPrompt
            }
        }

        @MainActor
        var processExited: Bool { callbackContext.status.pointee.child_exited }

        /// Send text to the terminal using paste semantics. This doesn't send key events, so keyboard
        /// shortcuts and other encodings do not take effect. Bracketed paste framing is applied when
        /// the terminal has enabled it.
        @MainActor
        func sendText(_ text: String) {
            guard !text.isEmpty else { return }
            var bracketed = false
            withInput { input in
                bracketed = input.bracketedPaste
                input.scrollToBottom()
                return true
            }
            guard !callbackContext.status.pointee.read_only, let worker = callbackContext.workers?.io else { return }
            var contents = text
            contents.withUTF8 { bytes in
                let frame = TerminalPasteFrame(bytes: bytes, bracketed: bracketed)
                worker.enqueueWrite(count: frame.count, fill: frame.write)
            }
        }

        /// Returns the modifiers that participate in text translation for key
        /// events on this surface. This honors configuration such as
        /// `macos-option-as-alt`, which may exclude option from translation.
        ///
        /// - Parameter mods: The full set of modifiers for the key event.
        /// - Returns: The subset of `mods` to use for keyboard layout translation.
        @MainActor
        func keyTranslationMods(_ mods: Input.Mods) -> Input.Mods {
            guard mods.contains(.alt) else { return mods }
            let useAlt: Bool
            switch callbackContext.status.pointee.policy.option_as_alt {
            case 0: useAlt = false
            case 1: useAlt = true
            case 2: useAlt = !mods.contains(.altRight)
            case 3: useAlt = mods.contains(.altRight)
            default: useAlt = app.layoutUsesAlt()
            }
            return useAlt ? mods.subtracting(.alt) : mods
        }

        /// Send a key event to the terminal.
        ///
        /// This sends the full key event including modifiers, action type, and text to the terminal.
        /// Unlike `sendText`, this method processes keyboard shortcuts, key bindings, and terminal
        /// encoding based on the complete key event information.
        ///
        /// - Parameter event: The key event to send to the terminal
        @MainActor @discardableResult
        func sendKeyEvent(_ event: Input.KeyEvent) -> Bool {
            event.withCValue { keyEvent($0, probe: false) > 0 }
        }

        @MainActor
        func keyIsBinding(_ event: Input.KeyEvent) -> Input.BindingFlags? {
            event.withCValue { value in
                guard value.action != GHOSTTY_ACTION_RELEASE else { return nil }
                let flags = keyEvent(value, probe: true)
                return flags < 0 ? nil : Input.BindingFlags(cFlags: ghostty_binding_flags_e(rawValue: UInt32(flags)))
            }
        }

        @MainActor
        private func keyEvent(_ value: ghostty_input_key_s, probe: Bool) -> Int32 {
            var key = value
            let mods = callbackContext.status.pointee.policy.mappedModifiers(UInt16(truncatingIfNeeded: key.mods.rawValue))
            key.mods = ghostty_input_mods_e(rawValue: UInt32(mods))
            if probe { return callbackContext.keys.match(key).map { Int32($0.entry.flags.rawValue) } ?? -1 }
            return (dispatchBindingKey(key) ?? dispatchTerminalKey(key)) ? 1 : 0
        }

        @MainActor
        private func releasePressedKeys() {
            let status = callbackContext.status
            guard status.pointee.has_pressed_key else { return }
            var key = status.pointee.pressed_key
            status.pointee.has_pressed_key = false
            key.action = GHOSTTY_ACTION_RELEASE
            let original = key.physical_key
            if original != GHOSTTY_KEY_UNIDENTIFIED { _ = keyEvent(key, probe: false) }
            func release(_ modifier: ghostty_input_mods_e, _ right: ghostty_input_key_e, _ left: ghostty_input_key_e) {
                guard key.mods.rawValue & modifier.rawValue != 0 else { return }
                key.mods = ghostty_input_mods_e(rawValue: key.mods.rawValue & ~modifier.rawValue)
                if original != right { key.physical_key = right; _ = keyEvent(key, probe: false) }
                if original != left { key.physical_key = left; _ = keyEvent(key, probe: false) }
            }
            release(GHOSTTY_MODS_SHIFT, GHOSTTY_KEY_SHIFT_RIGHT, GHOSTTY_KEY_SHIFT_LEFT)
            release(GHOSTTY_MODS_CTRL, GHOSTTY_KEY_CONTROL_RIGHT, GHOSTTY_KEY_CONTROL_LEFT)
            release(GHOSTTY_MODS_ALT, GHOSTTY_KEY_ALT_RIGHT, GHOSTTY_KEY_ALT_LEFT)
            release(GHOSTTY_MODS_SUPER, GHOSTTY_KEY_META_RIGHT, GHOSTTY_KEY_META_LEFT)
        }

        /// Whether the terminal has captured mouse input.
        ///
        /// When the mouse is captured, the terminal application is receiving mouse events
        /// directly rather than the host system handling them. This typically occurs when
        /// a terminal application enables mouse reporting mode.
        @MainActor
        var mouseCaptured: Bool {
            var captured = false
            withInput { input in
                captured = input.mouseCaptured
                return false
            }
            return captured
        }

        /// Send a mouse button event to the terminal.
        ///
        /// This sends a complete mouse button event including the button state (press/release),
        /// which button was pressed, and any modifier keys that were held during the event.
        /// The terminal processes this event according to its mouse handling configuration.
        ///
        /// - Parameter event: The mouse button event to send to the terminal
        @MainActor @discardableResult
        func sendMouseButton(_ event: Input.MouseButtonEvent) -> Bool {
            let button = UInt8(event.button.cMouseButton.rawValue), phase = UInt8(event.action.cMouseState.rawValue)
            let mask: UInt16 = 1 << button
            if phase == 0 { callbackContext.status.pointee.pressed_buttons &= ~mask } else { callbackContext.status.pointee.pressed_buttons |= mask }
            return callbackContext.routePointer(.button(button, pressed: phase != 0), mods: UInt16(truncatingIfNeeded: event.mods.rawValue))
        }

        /// Send a mouse position event to the terminal.
        ///
        /// This reports the current mouse position to the terminal, which may be used
        /// for mouse tracking, hover effects, or other position-dependent features.
        /// The terminal will only receive these events if mouse reporting is enabled.
        ///
        /// - Parameter event: The mouse position event to send to the terminal
        @MainActor
        func sendMousePos(_ event: Input.MousePosEvent) {
            let status = callbackContext.status
            let x = Float(event.x) * status.pointee.layout.scale_x, y = Float(event.y) * status.pointee.layout.scale_y
            // Repeated AppKit motion at the same backing pixel must not unhide the pointer.
            if abs(status.pointee.pointer_x - x) < 1 && abs(status.pointee.pointer_y - y) < 1 { return }
            status.pointee.pointer_x = x
            status.pointee.pointer_y = y
            _ = callbackContext.routePointer(.motion, mods: UInt16(truncatingIfNeeded: event.mods.rawValue))
        }

        /// Send a mouse scroll event to the terminal.
        ///
        /// This sends scroll wheel input to the terminal with delta values for both
        /// horizontal and vertical scrolling, along with precision and momentum information.
        /// The terminal processes this according to its scroll handling configuration.
        ///
        /// - Parameter event: The mouse scroll event to send to the terminal
        @MainActor
        func sendMouseScroll(_ event: Input.MouseScrollEvent) {
            withInput(wheel: true) { target in
                wheel.scroll(x: event.x, y: event.y, precise: event.mods.precision, target: target)
            }
        }

        /// Perform a keybinding action.
        ///
        /// The action can be any valid keybind parameter. e.g. `keybind = goto_tab:4`
        /// you can perform `goto_tab:4` with this.
        ///
        /// Returns true if the action was performed. Invalid actions return false.
        @MainActor
        func perform(action: String) -> Bool {
            if let fixed = Command(rawValue: action) { return perform(fixed) }
            guard !action.isEmpty, let command = callbackContext.keys.bindings?.parse(action) else { return false }
            return perform(binding: command)
        }
    }
}
