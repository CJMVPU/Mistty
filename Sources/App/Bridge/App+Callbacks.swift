import SwiftUI
import UniformTypeIdentifiers
import UserNotifications
import AppKit

// Borrowed C callback values are decoded/copied here before dispatch to native UI.
// Core invokes these callbacks synchronously on the main actor, except wakeup.
extension TerminalRuntime.App {
    // MARK: Terminal callbacks (macOS)

    nonisolated static func wakeup(_ userdata: UnsafeMutableRawPointer?) {
        guard let userdata else { return }
        Unmanaged<TerminalRuntime.App>.fromOpaque(userdata).takeUnretainedValue().requestTick()
    }

    nonisolated func requestTick() {
        guard wakeupGate.request() else { return }
        // Clear before draining: a producer racing with the drain can queue
        // the next tick. Keep the owner weak during teardown.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            wakeupGate.beginTick()
            appTick()
        }
    }

    static func surfaceContext(from userdata: UnsafeMutableRawPointer?) -> TerminalRuntime.SurfaceCallbackContext? {
        guard let userdata else { return nil }
        return Unmanaged<TerminalRuntime.SurfaceCallbackContext>.fromOpaque(userdata).takeUnretainedValue()
    }

    static func surfaceUserdata(from userdata: UnsafeMutableRawPointer?) -> TerminalRuntime.SurfaceView? {
        surfaceContext(from: userdata)?.view
    }

    /// Decode surface-only action targets once; callers keep their own handling
    /// result and payload semantics. Borrowed payloads stay in this synchronous call.
    static func surfaceView(for target: ApplicationActionTarget, action: String = #function) -> TerminalRuntime.SurfaceView? {
        guard target.tag == TargetTag.surface else {
            TerminalRuntime.logger.warning("\(action, privacy: .public) requires a surface target")
            return nil
        }
        return surfaceUserdata(from: target.surface_userdata)
    }

    // MARK: Actions (macOS)

    static func action(_ app: TerminalRuntime.App, target: ApplicationActionTarget, action: ApplicationAction) -> Bool {
        // Make sure it a target we understand so all our action handlers can assert
        switch target.tag {
        case TargetTag.app, TargetTag.surface:
            break

        default:
            TerminalRuntime.logger.warning("unknown action target=\(target.tag.rawValue, privacy: .public)")
            return false
        }

        // TerminalRuntime.Action dispatch
        switch action.tag {
        case ActionKind.quit:
            quit(app)

        case ActionKind.newWindow:
            newWindow(app, target: target)

        case ActionKind.newTab:
            newTab(app, target: target)

        case ActionKind.newSplit:
            newSplit(app, target: target, direction: action.action.new_split)

        case ActionKind.closeTab:
            closeTab(app, target: target, mode: action.action.close_tab_mode)

        case ActionKind.closeWindow:
            closeWindow(app, target: target)

        case ActionKind.moveTab:
            return moveTab(app, target: target, move: action.action.move_tab)

        case ActionKind.moveTabToNewWindow:
            return moveTabToNewWindow(app, target: target)

        case ActionKind.gotoTab:
            return gotoTab(app, target: target, tab: action.action.goto_tab)

        case ActionKind.gotoSplit:
            return gotoSplit(app, target: target, direction: action.action.goto_split)

        case ActionKind.gotoWindow:
            return gotoWindow(app, target: target, direction: action.action.goto_window)

        case ActionKind.resizeSplit:
            return resizeSplit(app, target: target, resize: action.action.resize_split)

        case ActionKind.equalizeSplits:
            equalizeSplits(app, target: target)

        case ActionKind.toggleSplitZoom:
            return toggleSplitZoom(app, target: target)

        case ActionKind.desktopNotification:
            showDesktopNotification(app, target: target, n: action.action.desktop_notification)

        case ActionKind.setTitle:
            setTitle(app, target: target, v: action.action.set_title)

        case ActionKind.setTabTitle:
            return setTabTitle(app, target: target, v: action.action.set_tab_title)

        case ActionKind.promptTitle:
            return promptTitle(app, target: target, v: action.action.prompt_title)

        case ActionKind.pwd:
            pwdChanged(app, target: target, v: action.action.pwd)

        case ActionKind.openConfig:
            app.openConfig()

        case ActionKind.floatWindow:
            toggleFloatWindow(app, target: target, mode: action.action.float_window)

        case ActionKind.secureInput:
            toggleSecureInput(app, target: target, mode: action.action.secure_input)

        case ActionKind.resetWindowSize:
            resetWindowSize(app, target: target)

        case ActionKind.rendererHealth:
            rendererHealth(app, target: target, v: action.action.renderer_health)

        case ActionKind.toggleCommandPalette:
            toggleCommandPalette(app, target: target)

        case ActionKind.toggleMaximize:
            toggleMaximize(app, target: target)

        case ActionKind.toggleQuickTerminal:
            toggleQuickTerminal(app, target: target)

        case ActionKind.toggleVisibility:
            toggleVisibility(app, target: target)

        case ActionKind.toggleBackgroundOpacity:
            toggleBackgroundOpacity(app, target: target)

        case ActionKind.progressReport:
            progressReport(app, target: target, v: action.action.progress_report)

        case ActionKind.colorChange:
            colorChange(app, target: target, change: action.action.color_change)

        case ActionKind.ringBell:
            ringBell(app, target: target)

        case ActionKind.checkForUpdates:
            checkForUpdates(app)

        case ActionKind.undo:
            return undo(app, target: target)

        case ActionKind.redo:
            return redo(app, target: target)

        case ActionKind.scrollbar:
            scrollbar(app, target: target, v: action.action.scrollbar)

        case ActionKind.closeAllWindows:
            closeAllWindows(app, target: target)

        case ActionKind.commandFinished:
            commandFinished(app, target: target, v: action.action.command_finished)

        case ActionKind.presentTerminal:
            return presentTerminal(app, target: target)

        case ActionKind.copyTitleToClipboard:
            return copyTitleToClipboard(app, target: target)

        default:
            TerminalRuntime.logger.warning("unknown action action=\(action.tag.rawValue, privacy: .public)")
            return false
        }

        // If we reached here then we assume performed since all unknown actions
        // are captured in the switch and return false.
        return true
    }

    static func quit(_ app: TerminalRuntime.App) {
        // We want to quit, start that process
        NSApplication.shared.terminate(nil)
    }

    private static func checkForUpdates(
        _ app: TerminalRuntime.App
    ) {
        if let appDelegate = app.delegate as? AppDelegate {
            appDelegate.checkForUpdates(nil)
        }
    }

    static func openLink(_ value: String, osc8: Bool) -> Bool {
        // OSC 8 targets are producer-controlled terminal output. Keep them
        // out of the unrestricted generic opener so unsafe local files and
        // deceptive targets cannot reach Launch Services directly.
        if osc8 {
            return openUntrustedURL(value)
        }

        // If the URL doesn't have a valid scheme we assume its a file path. The URL
        // initializer will gladly take invalid URLs (e.g. plain file paths) and turn
        // them into schema-less URLs, but these won't open properly in text editors.
        // See: https://github.com/ghostty-org/mistty/issues/8763
        let url: URL
        if let candidate = URL(string: value), candidate.scheme != nil {
            url = candidate
        } else {
            // Expand ~ to the user's home directory so that file paths
            // like ~/Documents/file.txt resolve correctly.
            let expandedPath = NSString(string: value).standardizingPath
            url = URL(filePath: expandedPath)
        }

        return openExport(url, text: false)
    }

    static func openExport(_ url: URL, text: Bool) -> Bool {
        if text, let editor = NSWorkspace.shared.defaultApplicationURL(forExtension: url.pathExtension) ?? NSWorkspace.shared.defaultTextEditor {
            NSWorkspace.shared.open([url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
            return true
        }
        return NSWorkspace.shared.open(url)
    }

    private static func openUntrustedURL(_ value: String) -> Bool {
        let target = UntrustedURL(value)
        switch target.decision {
        case .allow(let url):
            _ = NSWorkspace.shared.open(url)

        case .confirm(let url):
            UntrustedURLAlert.presentConfirmation(
                for: url,
                displayString: target.displayString
            )

        case .deny(let reason):
            UntrustedURLAlert.presentBlock(
                reason: reason,
                displayString: target.displayString
            )
        }

        return true
    }

    static func showDesktopNotification(
        _ app: TerminalRuntime.App,
        target: ApplicationActionTarget,
        n: ActionDesktopNotification) {
        guard let titleBytes = n.title, let bodyBytes = n.body,
              app.notificationLimiter.admit(title: .init(start: titleBytes, count: strlen(titleBytes)),
                                             body: .init(start: bodyBytes, count: strlen(bodyBytes))),
              let surfaceView = self.surfaceView(for: target),
              let title = String(cString: titleBytes, encoding: .utf8),
              let body = String(cString: bodyBytes, encoding: .utf8) else { return }
        showDesktopNotification(surfaceView, title: title, body: body)
    }

    private static func showDesktopNotification(
        _ surfaceView: TerminalRuntime.SurfaceView,
        title: String,
        body: String,
        requireFocus: Bool = true) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { _, error in
            if let error = error {
                TerminalRuntime.logger.error("Error while requesting notification authorization: \(error, privacy: .public)")
            }
        }

        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized else { return }
            DispatchQueue.main.async {
                surfaceView.showUserNotification(
                    title: title,
                    body: body,
                    requireFocus: requireFocus
                )
            }
        }
    }

    static func commandFinished(
        _ app: TerminalRuntime.App,
        target: ApplicationActionTarget,
        v: ActionCommandFinished
    ) {
        guard let surfaceView = self.surfaceView(for: target) else { return }

        // Determine if we even care about command finish notifications
        let config = app.config
        switch config.notifyOnCommandFinish {
        case .never:
            return

        case .unfocused:
            if surfaceView.focused { return }

        case .always:
            break
        }

        // Determine if the command was slow enough
        let duration = Duration.nanoseconds(v.duration)
        guard Duration.nanoseconds(v.duration) >= config.notifyOnCommandFinishAfter else { return }

        let actions = config.notifyOnCommandFinishAction

        if actions.contains(.bell) {
            surfaceView.ringBell()
        }

        if actions.contains(.notify) {
            let title: String
            if v.exit_code < 0 {
                title = "Command Finished"
            } else if v.exit_code == 0 {
                title = "Command Succeeded"
            } else {
                title = "Command Failed"
            }

            let body: String
            let formattedDuration = duration.formatted(
                .units(
                    allowed: [.hours, .minutes, .seconds, .milliseconds],
                    width: .abbreviated,
                    fractionalPart: .hide
                )
            )
            if v.exit_code < 0 {
                body = "Command took \(formattedDuration)."
            } else {
                body = "Command took \(formattedDuration) and exited with code \(v.exit_code)."
            }

            showDesktopNotification(
                surfaceView,
                title: title,
                body: body,
                requireFocus: false
            )
        }
    }

}

/// The host applies one rate limit across all sessions. Only admitted events advance the clock.
struct DesktopNotificationLimiter {
    private var last: (instant: SuspendingClock.Instant, bytes: Data)?

    mutating func admit(title: UnsafeRawBufferPointer, body: UnsafeRawBufferPointer,
                        at now: SuspendingClock.Instant = .now) -> Bool {
        if let last, last.instant.duration(to: now) < .seconds(1) { return false }
        var bytes = Data(title)
        bytes.append(contentsOf: body)
        if let last, last.instant.duration(to: now) < .seconds(5), last.bytes == bytes { return false }
        last = (now, bytes)
        return true
    }
}
