import SwiftUI
import UniformTypeIdentifiers
import UserNotifications
import AppKit

extension TerminalRuntime.App {
    static func setTitle(target: ApplicationActionTarget, bytes: [UInt8]) {
        guard let context = target.context else { return }
        context.storeTitle(bytes)
        if let title = String(bytes: bytes, encoding: .utf8) { context.view?.setTitle(title) }
    }

    static func setTabTitle(target: ApplicationActionTarget, title: String) -> Bool {
        guard let view = target.context?.view, let controller = view.windowRegistry.owner(of: view) else { return false }
        controller.titleOverride = title.isEmpty ? nil : title
        return true
    }

    static func copyTitleToClipboard(
        _ app: TerminalRuntime.App,
        target: ApplicationActionTarget) -> Bool {
        switch target.scope {
        case .surface:
            guard let surfaceView = target.context?.view else { return false }
            let title = surfaceView.title
            if title.isEmpty { return false }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(title, forType: .string)
            return true

        case .app:
            return false
        }
    }

    static func promptTitle(
        _ app: TerminalRuntime.App,
        target: ApplicationActionTarget,
        v promptTitle: TerminalRuntime.Action.PromptTitle) -> Bool {
        switch promptTitle {
        case .surface:
            switch target.scope {
            case .app:
                TerminalRuntime.logger.warning("set title prompt does nothing with an app target")
                return false

            case .surface:
                guard let surfaceView = target.context?.view else { return false }
                surfaceView.promptTitle()
                return true
            }

        case .tab:
            switch target.scope {
            case .app:
                let registry = app.windowRegistry
                guard let controller = registry.windowControllers.first(where: { $0.window?.isMainWindow == true })
                        ?? registry.windowControllers.first(where: { $0.window?.isKeyWindow == true })
                else { return false }
                controller.promptTabTitle()
                return true

            case .surface:
                guard let surfaceView = target.context?.view else { return false }
                guard let controller = surfaceView.windowRegistry.owner(of: surfaceView) else { return false }
                controller.promptTabTitle()
                return true
            }
        }
    }

    static func setMouseShape(
        _ app: TerminalRuntime.App,
        target: ApplicationActionTarget,
        shape: ActionMouseShape) {
        guard let surfaceView = self.surfaceView(for: target) else { return }
        if let style = CursorStyle(coreShape: shape) { surfaceView.setCursorShape(style) }
    }

    static func resetWindowSize(
        _ app: TerminalRuntime.App,
        target: ApplicationActionTarget) {
        guard let surfaceView = self.surfaceView(for: target) else { return }
        (surfaceView.windowRegistry.owner(of: surfaceView) as? TerminalController)?.returnToDefaultSize(nil)
    }

    static func rendererHealth(
        _ app: TerminalRuntime.App,
        target: ApplicationActionTarget,
        v: ActionRendererHealth) {
        guard let surfaceView = self.surfaceView(for: target) else { return }
        surfaceView.updateRendererHealth(v == ActionRendererHealth.healthy)
    }

    static func progressReport(
        _ app: TerminalRuntime.App,
        target: ApplicationActionTarget,
        v: ActionProgressReport) {
        guard let surfaceView = self.surfaceView(for: target) else { return }
        let config = app.config

        guard config.progressStyle else {
            TerminalRuntime.logger.debug("progress_report action blocked by config")
            DispatchQueue.main.async {
                surfaceView.progressReport = nil
            }
            return
        }

        let progressReport = TerminalRuntime.Action.ProgressReport(c: v)
        DispatchQueue.main.async {
            if progressReport.state == .remove {
                surfaceView.progressReport = nil
            } else {
                surfaceView.progressReport = progressReport
            }
        }
    }

    static func colorChange(
        _ app: TerminalRuntime.App,
        target: ApplicationActionTarget,
        change: ActionColorChange) {
            switch target.scope {
            case .app:
                TerminalRuntime.logger.warning("color change does nothing with an app target")
                return

            case .surface:
                guard let surfaceView = target.context?.view else { return }
                surfaceView.acceptColorChange(TerminalRuntime.Action.ColorChange(c: change))
            }
    }
}
