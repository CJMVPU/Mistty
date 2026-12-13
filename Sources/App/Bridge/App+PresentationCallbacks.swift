import SwiftUI
import UniformTypeIdentifiers
import UserNotifications
import AppKit

extension TerminalRuntime.App {
    static func setTitle(
        _ app: TerminalRuntime.App,
        target: ApplicationActionTarget,
        v: ActionSetTitle) {
        guard target.tag == TargetTag.surface, let context = surfaceContext(from: target.surface_userdata), let bytes = v.title else { return }
        context.storeTitle(bytes, count: strlen(bytes))
        if let title = String(cString: bytes, encoding: .utf8) { context.view?.setTitle(title) }
    }

    static func setTabTitle(
        _ app: TerminalRuntime.App,
        target: ApplicationActionTarget,
        v: ActionSetTitle
    ) -> Bool {
        switch target.tag {
        case TargetTag.app:
            TerminalRuntime.logger.warning("set tab title does nothing with an app target")
            return false

        case TargetTag.surface:
            guard let title = String(cString: v.title!, encoding: .utf8) else { return false }
            let titleOverride = title.isEmpty ? nil : title
            guard let surfaceView = self.surfaceUserdata(from: target.surface_userdata) else { return false }
            guard let controller = surfaceView.windowRegistry.owner(of: surfaceView) else { return false }
            controller.titleOverride = titleOverride
            return true

        default:
            assertionFailure()
            return false
        }
    }

    static func copyTitleToClipboard(
        _ app: TerminalRuntime.App,
        target: ApplicationActionTarget) -> Bool {
        switch target.tag {
        case TargetTag.surface:
            guard let surfaceView = self.surfaceUserdata(from: target.surface_userdata) else { return false }
            let title = surfaceView.title
            if title.isEmpty { return false }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(title, forType: .string)
            return true

        default:
            return false
        }
    }

    static func promptTitle(
        _ app: TerminalRuntime.App,
        target: ApplicationActionTarget,
        v: ActionPromptTitle) -> Bool {
        let promptTitle = TerminalRuntime.Action.PromptTitle(v)
        switch promptTitle {
        case .surface:
            switch target.tag {
            case TargetTag.app:
                TerminalRuntime.logger.warning("set title prompt does nothing with an app target")
                return false

            case TargetTag.surface:
                guard let surfaceView = self.surfaceUserdata(from: target.surface_userdata) else { return false }
                surfaceView.promptTitle()
                return true

            default:
                assertionFailure()
                return false
            }

        case .tab:
            switch target.tag {
            case TargetTag.app:
                let registry = app.windowRegistry
                guard let controller = registry.windowControllers.first(where: { $0.window?.isMainWindow == true })
                        ?? registry.windowControllers.first(where: { $0.window?.isKeyWindow == true })
                else { return false }
                controller.promptTabTitle()
                return true

            case TargetTag.surface:
                guard let surfaceView = self.surfaceUserdata(from: target.surface_userdata) else { return false }
                guard let controller = surfaceView.windowRegistry.owner(of: surfaceView) else { return false }
                controller.promptTabTitle()
                return true

            default:
                assertionFailure()
                return false
            }
        }
    }

    static func pwdChanged(
        _ app: TerminalRuntime.App,
        target: ApplicationActionTarget,
        v: ActionPwd) {
        guard let surfaceView = self.surfaceView(for: target) else { return }
        guard let pwd = String(cString: v.pwd!, encoding: .utf8) else { return }
        surfaceView.pwd = pwd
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

    static func scrollbar(
        _ app: TerminalRuntime.App,
        target: ApplicationActionTarget,
        v: ActionScrollbar) {
        guard let surfaceView = self.surfaceView(for: target) else { return }

        let scrollbar = TerminalRuntime.Action.Scrollbar(c: v)
        surfaceView.updateScrollbar(scrollbar)
    }

    static func colorChange(
        _ app: TerminalRuntime.App,
        target: ApplicationActionTarget,
        change: ActionColorChange) {
            switch target.tag {
            case TargetTag.app:
                TerminalRuntime.logger.warning("color change does nothing with an app target")
                return

            case TargetTag.surface:
                guard let surfaceView = self.surfaceUserdata(from: target.surface_userdata) else { return }
                surfaceView.acceptColorChange(TerminalRuntime.Action.ColorChange(c: change))

            default:
                assertionFailure()
            }
    }
}
