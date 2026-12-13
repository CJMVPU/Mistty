import SwiftUI
import Observation
import UniformTypeIdentifiers
import UserNotifications
import GhosttyKit
import AppKit

protocol GhosttyAppDelegate: AnyObject {
    /// Called when a callback needs access to a specific surface. This should return nil
    /// when the surface is no longer valid.
    func findSurface(forUUID uuid: UUID) -> Ghostty.SurfaceView?
}

extension Ghostty {
    @MainActor @Observable final class App {
        enum Readiness: String {
            case loading, error, ready
        }

        /// Optional delegate
        @ObservationIgnored weak var delegate: GhosttyAppDelegate?

        /// The readiness value of the state.
        var readiness: Readiness = .loading

        /// The global app configuration. This defines the app level configuration plus any behavior
        /// for new windows, tabs, etc. Note that when creating a new window, it may inherit some
        /// configuration (i.e. font size) from the previously focused window. This would override this.
        private(set) var config: Config

        /// The first core-computed startup grid size, shared by normal windows.
        /// Later font changes and moved splits cannot change window geometry.
        @ObservationIgnored var initialWindowContentSize: NSSize?

        /// Weak topology lookup, separate from loaded-window retention.
        @ObservationIgnored let windowRegistry = WindowRegistry()
        @ObservationIgnored let undoManager = ExpiringUndoManager()
        @ObservationIgnored nonisolated let wakeupGate = AppWakeupGate()

        /// User-facing editing and persistence are owned by the settings window.
        @ObservationIgnored private var settingsStore: SettingsStore?
        @ObservationIgnored private(set) var settingsController: SettingsController?
        private(set) var startupConfigurationErrors: [String] = []
        @ObservationIgnored private let mailbox = AppEventMailbox()
        @ObservationIgnored let fontRegistry = FontGridRegistry()
        @ObservationIgnored private(set) var app: UnsafeMutablePointer<ghostty_runtime_config_s>?

        // Include sessions retained by undo or detached from a window.
        @ObservationIgnored private var darkAppearance = false
        @ObservationIgnored private var isFocused = true
        @ObservationIgnored private var cachedLayoutUsesAlt: Bool?
        @ObservationIgnored weak var lastFocusedSurface: Surface?
        // A process-wide nonzero sequence prevents queued work from ever targeting a reused address.
        private static var nextSessionID = UInt64.random(in: 1...UInt64.max)
        @ObservationIgnored var notificationLimiter = DesktopNotificationLimiter()
        @ObservationIgnored private var hasStartedSession = false
        @ObservationIgnored private var startingSessions = 0
        @ObservationIgnored private var sessions: [SurfaceCallbackContext] = []
        #if CGHOSTTY_TESTING
        @ObservationIgnored var onTerminalGridForTesting: ((TerminalStorage) -> Void)?
        @ObservationIgnored var onTerminalEngineForTesting: ((SurfaceCallbackContext) -> Void)?
        @ObservationIgnored var onPreparedSessionForTesting: ((SurfaceCallbackContext) -> Void)?
        #endif

        /// True if we need to confirm before quitting.
        var needsConfirmQuit: Bool {
            sessions.contains { $0.surface?.needsQuitConfirmation == true }
        }

        init(configPath: String? = nil) {
            // Initialize the global configuration.
            if configPath == "/dev/null" {
                self.config = Config(at: configPath)
            } else if let source = configPath.map({ URL(fileURLWithPath: $0) }) ?? ConfigurationPath.legacy.appURL {
                let directory = configPath == nil ? nil : source.deletingLastPathComponent()
                    .appendingPathComponent(".settings-state-" + source.lastPathComponent)
                let store = SettingsStore(legacySource: source, directory: directory)
                self.settingsStore = store
                self.config = Config(handle: store.load())
                self.startupConfigurationErrors = self.config.errors
            } else {
                self.config = Config(at: "/dev/null")
                self.startupConfigurationErrors = ["Could not locate the application settings directory. Using built-in defaults."]
            }
            if self.config.config == nil {
                readiness = .error
                return
            }

            // Create our "runtime" config. The "runtime" is the configuration that ghostty
            // uses to interface with the application runtime environment.
            let runtime = ghostty_runtime_config_s(
                mailbox: Unmanaged.passUnretained(mailbox).toOpaque(),
                fonts: .init(owner: Unmanaged.passUnretained(fontRegistry).toOpaque())
            )

            guard let storage = malloc(MemoryLayout<ghostty_runtime_config_s>.stride)?.bindMemory(to: ghostty_runtime_config_s.self, capacity: 1) else {
                readiness = .error
                return
            }
            storage.initialize(to: runtime)
            self.app = storage
            DispatchQueue.global(qos: .utility).async { warmFontRegistry() }
            TerminalPipelines.warmup()
            // Set our initial focus state
            isFocused = NSApp.isActive

            let center = NotificationCenter.default
            center.addObserver(
                self,
                selector: #selector(keyboardSelectionDidChange(notification:)),
                name: NSTextInputContext.keyboardSelectionDidChangeNotification,
                object: nil)
            center.addObserver(
                self,
                selector: #selector(applicationDidBecomeActive(notification:)),
                name: NSApplication.didBecomeActiveNotification,
                object: nil)
            center.addObserver(
                self,
                selector: #selector(applicationDidResignActive(notification:)),
                name: NSApplication.didResignActiveNotification,
                object: nil)
            self.readiness = .ready
        }

        isolated deinit {
            if let app {
                self.app = nil
                app.deinitialize(count: 1)
                free(app)
            }
            NotificationCenter.default.removeObserver(self)
        }

        func acceptConfiguration(_ config: Config) {
            self.config = config
            windowRegistry.registeredControllers.forEach { $0.acceptConfiguration(config) }
            (delegate as? AppDelegate)?.acceptConfiguration(config)
        }

        var isReady: Bool { app != nil }

        var hasGlobalKeyBindings: Bool {
            app != nil && config.keyBindings?.hasGlobal == true
        }

        @discardableResult
        func sendKeyEvent(_ event: Input.KeyEvent) -> Bool {
            guard app != nil, let bindings = config.keyBindings else { return false }
            return event.withCValue { value in
                bindings.dispatch(value, focused: isFocused, perform: dispatchBinding)
            }
        }

        func dispatchBinding(_ binding: ConfigurationKeyBindings.Action) {
            switch binding {
            case .ignore: break
            case let .application(tag):
                var action = ghostty_action_s()
                action.tag = tag
                _ = Self.action(self, target: .init(tag: GHOSTTY_TARGET_APP, target: .init(), surface_userdata: nil), action: action)
            case let .surface(operand):
                visitSessions { $0.perform(binding: operand) }
            }
        }

        func setColorScheme(dark: Bool) {
            guard app != nil, darkAppearance != dark else { return }
            darkAppearance = dark
            applyTheme()
        }

        func makeSurface(view: SurfaceView, configuration: SurfaceConfiguration, pty: SessionPTY) -> Surface? {
            guard let app else { return nil }
            let context = SurfaceCallbackContext(view: view, pty: pty)
            var configuration = configuration
            if configuration.workingDirectory == nil, let lastFocusedSurface,
               config.snapshot.inheritance.includesDirectory(configuration.context) {
                configuration.workingDirectory = SurfaceConfiguration(
                    inheriting: lastFocusedSurface, context: configuration.context,
                    policy: config.snapshot.inheritance).workingDirectory
            }
            let status = context.status
            status.pointee.session_id = Self.nextSessionID
            Self.nextSessionID &+= 1
            if Self.nextSessionID == 0 { Self.nextSessionID = 1 }
            status.pointee.initial_session = !hasStartedSession && !sessions.contains { $0.status.pointee.core_started }
            startingSessions += 1
            defer {
                if status.pointee.core_started { hasStartedSession = true }
                startingSessions -= 1
                if startingSessions == 0 { requestTick() }
            }
            sessions.append(context)
            context.status.pointee.dark = darkAppearance
            let effective = config.applyingAppearance(dark: darkAppearance)
            context.keys.bindings = effective.keyBindings
            context.selectionPolicy = effective.selectionPolicy
            context.exitThreshold = effective.abnormalCommandExitRuntime
            let surface: Surface? = effective.withSessionSource { source, defaults, title, plan in
                status.pointee.layout.open(scale: Double(view.layer?.contentsScale ?? 1), defaults: defaults.layout)
                return configuration.withLaunch(initialSession: status.pointee.initial_session, dark: status.pointee.dark,
                                                defaults: defaults, id: status.pointee.session_id) { launch, io, command in
                    guard context.prepareWorkers(io: io) else { return nil }
                    if let title {
                        context.storeTitle(title, count: strlen(title))
                    } else if command.count > 0, let first = command.arguments?.pointee, let bytes = first.bytes {
                        context.storeTitle(bytes, count: first.count)
                    }
                    return context.open(app: self, runtime: app, source: source, font: (plan, configuration.fontSize ?? 0),
                                        launch: &launch, traceDirectory: defaults.trace_directory)
                }
            } ?? nil
            if surface == nil { removeSession(context) }
            return surface
        }

        @discardableResult
        func withSession(_ id: UInt64, _ visit: (Surface) -> Void) -> Bool {
            guard let session = sessions.first(where: { $0.status.pointee.session_id == id })?.surface else { return false }
            withExtendedLifetime(session) { visit(session) }
            return true
        }

        func containsSession(_ context: SurfaceCallbackContext) -> Bool {
            context.surface != nil && sessions.contains { $0 === context }
        }

        func removeSession(_ context: SurfaceCallbackContext) {
            guard let index = sessions.firstIndex(where: { $0 === context }) else { return }
            sessions.swapAt(index, sessions.count - 1)
            sessions.removeLast()
        }

        /// Snapshot registration order. Each context resolves its weak surface immediately
        /// before the call, so removed or replaced sessions cannot receive an earlier broadcast.
        func visitSessions(_ visit: (Surface) -> Bool) {
            for context in sessions {
                guard let session = context.surface else { continue }
                if !visit(session) { logger.warning("Session operation failed") }
            }
        }

        // MARK: App Operations

        private func deliverEvent(_ event: ghostty_app_event_s) -> Bool {
            switch event.kind {
            case GHOSTTY_APP_EVENT_OPEN_CONFIG:
                openConfig()
            case GHOSTTY_APP_EVENT_NEW_WINDOW:
                if !withSession(event.session_id, { _ = TerminalController.newWindow(self, withBaseConfig: $0.windowConfiguration) }) {
                    _ = TerminalController.newWindow(self)
                }
            case GHOSTTY_APP_EVENT_CLOSE:
                withSession(event.session_id) { $0.requestClose() }
            case GHOSTTY_APP_EVENT_QUIT:
                Self.quit(self)
                return false
            case GHOSTTY_APP_EVENT_TITLE_REPORT:
                withSession(event.session_id) { $0.callbackContext.reportTitle() }
            case GHOSTTY_APP_EVENT_BELL, GHOSTTY_APP_EVENT_MOUSE_SHAPE, GHOSTTY_APP_EVENT_PROGRESS, GHOSTTY_APP_EVENT_NOTICE, GHOSTTY_APP_EVENT_COLOR:
                withSession(event.session_id) { surface in
                    var target = ghostty_target_s()
                    target.tag = GHOSTTY_TARGET_SURFACE
                    target.surface_userdata = surface.callbackContext.host.pointee.userdata
                    switch event.kind {
                    case GHOSTTY_APP_EVENT_COLOR: Self.colorChange(self, target: target, change: event.detail.color)
                    case GHOSTTY_APP_EVENT_NOTICE:
                        let notice = Unmanaged<SessionNotice>.fromOpaque(event.detail.notice).takeUnretainedValue()
                        deliver(notice.content, target: target, context: surface.callbackContext)
                    case GHOSTTY_APP_EVENT_BELL: Self.ringBell(self, target: target)
                    case GHOSTTY_APP_EVENT_PROGRESS: Self.progressReport(self, target: target, v: event.detail.progress)
                    default: Self.setMouseShape(self, target: target, shape: event.detail.shape)
                    }
                }
            default:
                assertionFailure("Unknown App event")
                return false
            }
            return true
        }

        private func deliver(_ notice: SessionNotice.Content, target: ghostty_target_s, context: Ghostty.SurfaceCallbackContext) {
            // Read live configuration on delivery, including changes while the event waited.
            switch notice {
            case .kittyClipboard(let request): Self.handleClipboard(request, context: context)
            case .readSelection(let destination):
                Self.readSelection(destination, context: context)
            case .writeSelection(let destination, let bytes):
                Self.writeSelection(bytes, to: destination, context: context)
            case .commandStarted: context.commandStart = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            case .commandEnded(let status):
                guard let start = context.commandStart else { return }
                context.commandStart = nil
                let duration = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start
                Self.commandFinished(self, target: target, v: .init(exit_code: Int16(status), duration: duration))
            case .title(let title):
                guard !context.inputPolicy.hasTitle else { return }
                title.withUnsafeBytes { Self.setTitle(self, target: target, v: .init(title: $0.baseAddress!.assumingMemoryBound(to: CChar.self))) }
            case .directory(let directory):
                directory.withUnsafeBytes { Self.pwdChanged(self, target: target, v: .init(pwd: $0.baseAddress!.assumingMemoryBound(to: CChar.self))) }
            case .notification(let title, let body):
                guard context.inputPolicy.desktopNotifications else { return }
                title.withUnsafeBytes { first in
                    body.withUnsafeBytes { second in
                        let value = ghostty_action_desktop_notification_s(title: first.baseAddress!.assumingMemoryBound(to: CChar.self),
                                                                         body: second.baseAddress!.assumingMemoryBound(to: CChar.self))
                        Self.showDesktopNotification(self, target: target, n: value)
                    }
                }
            }
        }

        func appTick() {
            guard startingSessions == 0, app != nil else { return }
            if mailbox.drain(deliverEvent) { requestTick() }
            for context in sessions {
                guard let surface = context.surface else { continue }
                let receivedExit = withExtendedLifetime(surface) {
                    let worker = context.workers?.io
                    let notices = worker?.takeNotices()
                    context.flushSearch()
                    let feedback = context.presentation.flushFeedback()
                    if let healthy = feedback.healthy { context.view?.updateRendererHealth(healthy) }
                    if let bar = feedback.scrollbar {
                        context.view?.updateScrollbar(.init(c: .init(total: bar.total, offset: bar.offset, len: bar.length)))
                    }
                    if let failure = notices?.failure { surface.showFault(failure) }
                    if let value = notices?.passwordInput { surface.setPasswordInput(value) }
                    guard let worker, let exit = notices?.exit else { return false }
                    requestTick()
                    // Closing a child can synchronously reorder or remove sessions.
                    surface.childExited(exit, command: worker.displayCommand)
                    return true
                }
                if receivedExit { break }
            }
        }

        func openConfig() {
            guard let settingsStore else { return }
            if settingsController == nil { settingsController = SettingsController(store: settingsStore) }
            settingsController?.present()
        }

        /// Reapply the loaded configuration after a light/dark appearance change.
        func applyTheme() {
            updateConfig(config)
        }

        func updateConfig(_ source: Config) {
            guard app != nil, source.loaded else { return }
            let generation = source.frozen()
            visitSessions { $0.updateConfig(generation) }
            acceptConfiguration(generation.applyingAppearance(dark: darkAppearance))
        }

        func applyTheme(surface: Surface) {
            surface.updateConfig(config)
        }

        // MARK: Notifications

        func layoutUsesAlt() -> Bool {
            if let cachedLayoutUsesAlt { return cachedLayoutUsesAlt }
            guard let detected = KeyboardLayout.usesOptionAsAlt else { return false }
            cachedLayoutUsesAlt = detected
            return detected
        }

        @objc private func keyboardSelectionDidChange(notification: NSNotification) {
            cachedLayoutUsesAlt = nil
        }

        // Called when the app becomes active.
        @objc private func applicationDidBecomeActive(notification: NSNotification) {
            isFocused = true
            for controller in windowRegistry.windowControllers {
                for surface in controller.surfaceTree { surface.searchState?.readPasteboardNeedle() }
            }
        }

        // Called when the app becomes inactive.
        @objc private func applicationDidResignActive(notification: NSNotification) {
            isFocused = false
        }

        /// Determine if a given notification should be presented to the user when Ghostty is running in the foreground.
        func shouldPresentNotification(notification: UNNotification) -> Bool {
            let userInfo = notification.request.content.userInfo

            // We always require the notification to be attached to a surface.
            guard let uuidString = userInfo["surface"] as? String,
                  let uuid = UUID(uuidString: uuidString),
                  let surface = windowRegistry.surface(id: uuid),
                  let window = surface.window else { return false }

            // If we don't require focus then we're good!
            let requireFocus = userInfo["requireFocus"] as? Bool ?? true
            if !requireFocus { return true }

            return !window.isKeyWindow || !surface.focused
        }

        // MARK: User Notifications

        /// Handle a received user notification. This is called when a user notification is clicked or dismissed by the user
        func handleUserNotification(response: UNNotificationResponse) {
            let userInfo = response.notification.request.content.userInfo
            guard let uuidString = userInfo["surface"] as? String,
                  let uuid = UUID(uuidString: uuidString),
                  let surface = windowRegistry.surface(id: uuid) else { return }

            switch response.actionIdentifier {
            case UNNotificationDefaultActionIdentifier, Ghostty.userNotificationActionShow:
                // The user clicked on a notification
                surface.handleUserNotification(notification: response.notification, focus: true)
            case UNNotificationDismissActionIdentifier:
                // The user dismissed the notification
                surface.handleUserNotification(notification: response.notification, focus: false)
            default:
                break
            }
        }
    }
}
