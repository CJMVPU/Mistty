import SwiftUI
import UniformTypeIdentifiers
import UserNotifications
import AppKit

/// A target never extends the lifetime of a closing session.
@MainActor struct ApplicationActionTarget {
    enum Scope { case app, surface }
    let scope: Scope
    private(set) weak var context: TerminalRuntime.SurfaceCallbackContext?

    init(_ context: TerminalRuntime.SurfaceCallbackContext? = nil) {
        scope = context == nil ? .app : .surface
        self.context = context
    }
}

extension TerminalRuntime.App {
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

    /// Decode surface-only action targets once; callers keep their own handling
    /// result and payload semantics. Borrowed payloads stay in this synchronous call.
    static func surfaceView(for target: ApplicationActionTarget, action: String = #function) -> TerminalRuntime.SurfaceView? {
        guard target.scope == .surface else {
            TerminalRuntime.logger.warning("\(action, privacy: .public) requires a surface target")
            return nil
        }
        return target.context?.view
    }

    // MARK: Actions (macOS)

    static func action(_ app: TerminalRuntime.App, target: ApplicationActionTarget, action: ApplicationAction) -> Bool {
        switch action {
        case .quit:
            quit(app)

        case .newWindow:
            newWindow(app, target: target)

        case .newTab:
            newTab(app, target: target)

        case .newSplit(let value):
            newSplit(app, target: target, direction: value)

        case .closeTab(let value):
            closeTab(app, target: target, mode: value)

        case .closeWindow:
            closeWindow(app, target: target)

        case .moveTab(let value):
            return moveTab(app, target: target, move: value)

        case .moveTabToNewWindow:
            return moveTabToNewWindow(app, target: target)

        case .gotoTab(let value):
            return gotoTab(app, target: target, tab: value)

        case .gotoSplit(let value):
            return gotoSplit(app, target: target, direction: value)

        case .gotoWindow(let value):
            return gotoWindow(app, target: target, direction: value)

        case .resizeSplit(let direction, let amount):
            return resizeSplit(app, target: target, direction: direction, amount: amount)

        case .equalizeSplits:
            equalizeSplits(app, target: target)

        case .toggleSplitZoom:
            return toggleSplitZoom(app, target: target)

        case .setTitle(let title):
            guard let context = target.context else { return false }
            context.storeTitle(title.utf8)
            context.view?.setTitle(title)

        case .setTabTitle(let title), .setWindowTitle(let title):
            // Each native macOS tab is a window with its own controller.
            return setTabTitle(target: target, title: title)

        case .promptTitle(let value):
            return promptTitle(app, target: target, v: value)

        case .openConfig:
            app.openConfig()

        case .floatWindow(let value):
            toggleFloatWindow(app, target: target, mode: value)

        case .secureInput(let value):
            toggleSecureInput(app, target: target, mode: value)

        case .resetWindowSize:
            resetWindowSize(app, target: target)

        case .rendererHealth(let value):
            rendererHealth(app, target: target, v: value)

        case .toggleCommandPalette:
            toggleCommandPalette(app, target: target)

        case .toggleMaximize:
            toggleMaximize(app, target: target)

        case .toggleQuickTerminal:
            toggleQuickTerminal(app, target: target)

        case .toggleVisibility:
            toggleVisibility(app, target: target)

        case .toggleBackgroundOpacity:
            toggleBackgroundOpacity(app, target: target)

        case .checkForUpdates:
            checkForUpdates(app)

        case .undo:
            return undo(app, target: target)

        case .redo:
            return redo(app, target: target)

        case .closeAllWindows:
            closeAllWindows(app, target: target)

        case .presentTerminal:
            return presentTerminal(app, target: target)

        case .copyTitleToClipboard:
            return copyTitleToClipboard(app, target: target)

        }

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
        titleBytes: [UInt8], bodyBytes: [UInt8]) {
        guard let surfaceView = self.surfaceView(for: target),
              let title = String(bytes: titleBytes, encoding: .utf8),
              let body = String(bytes: bodyBytes, encoding: .utf8),
              titleBytes.withUnsafeBytes({ t in bodyBytes.withUnsafeBytes { app.notificationLimiter.admit(title: t, body: $0) } })
        else { return }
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
        exitCode: Int16, duration: Duration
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
        guard duration >= config.notifyOnCommandFinishAfter else { return }

        let actions = config.notifyOnCommandFinishAction

        if actions.contains(.bell) {
            surfaceView.ringBell()
        }

        if actions.contains(.notify) {
            let title: String
            if exitCode < 0 {
                title = "Command Finished"
            } else if exitCode == 0 {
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
            if exitCode < 0 {
                body = "Command took \(formattedDuration)."
            } else {
                body = "Command took \(formattedDuration) and exited with code \(exitCode)."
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
