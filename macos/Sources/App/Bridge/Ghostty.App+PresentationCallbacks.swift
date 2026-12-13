import SwiftUI
import UniformTypeIdentifiers
import UserNotifications
import GhosttyKit
import AppKit

extension Ghostty.App {
    static func setTitle(
        _ app: Ghostty.App,
        target: ghostty_target_s,
        v: ghostty_action_set_title_s) {
        guard target.tag == GHOSTTY_TARGET_SURFACE, let context = surfaceContext(from: target.surface_userdata), let bytes = v.title else { return }
        context.storeTitle(bytes, count: strlen(bytes))
        if let title = String(cString: bytes, encoding: .utf8) { context.view?.setTitle(title) }
    }

    static func setTabTitle(
        _ app: Ghostty.App,
        target: ghostty_target_s,
        v: ghostty_action_set_title_s
    ) -> Bool {
        switch target.tag {
        case GHOSTTY_TARGET_APP:
            Ghostty.logger.warning("set tab title does nothing with an app target")
            return false

        case GHOSTTY_TARGET_SURFACE:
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
        _ app: Ghostty.App,
        target: ghostty_target_s) -> Bool {
        switch target.tag {
        case GHOSTTY_TARGET_SURFACE:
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
        _ app: Ghostty.App,
        target: ghostty_target_s,
        v: ghostty_action_prompt_title_e) -> Bool {
        let promptTitle = Ghostty.Action.PromptTitle(v)
        switch promptTitle {
        case .surface:
            switch target.tag {
            case GHOSTTY_TARGET_APP:
                Ghostty.logger.warning("set title prompt does nothing with an app target")
                return false

            case GHOSTTY_TARGET_SURFACE:
                guard let surfaceView = self.surfaceUserdata(from: target.surface_userdata) else { return false }
                surfaceView.promptTitle()
                return true

            default:
                assertionFailure()
                return false
            }

        case .tab:
            switch target.tag {
            case GHOSTTY_TARGET_APP:
                let registry = app.windowRegistry
                guard let controller = registry.windowControllers.first(where: { $0.window?.isMainWindow == true })
                        ?? registry.windowControllers.first(where: { $0.window?.isKeyWindow == true })
                else { return false }
                controller.promptTabTitle()
                return true

            case GHOSTTY_TARGET_SURFACE:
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
        _ app: Ghostty.App,
        target: ghostty_target_s,
        v: ghostty_action_pwd_s) {
        guard let surfaceView = self.surfaceView(for: target) else { return }
        guard let pwd = String(cString: v.pwd!, encoding: .utf8) else { return }
        surfaceView.pwd = pwd
    }

    static func setMouseShape(
        _ app: Ghostty.App,
        target: ghostty_target_s,
        shape: ghostty_action_mouse_shape_e) {
        guard let surfaceView = self.surfaceView(for: target) else { return }
        if let style = CursorStyle(coreShape: shape) { surfaceView.setCursorShape(style) }
    }

    static func resetWindowSize(
        _ app: Ghostty.App,
        target: ghostty_target_s) {
        guard let surfaceView = self.surfaceView(for: target) else { return }
        (surfaceView.windowRegistry.owner(of: surfaceView) as? TerminalController)?.returnToDefaultSize(nil)
    }

    static func rendererHealth(
        _ app: Ghostty.App,
        target: ghostty_target_s,
        v: ghostty_action_renderer_health_e) {
        guard let surfaceView = self.surfaceView(for: target) else { return }
        surfaceView.updateRendererHealth(v == GHOSTTY_RENDERER_HEALTH_HEALTHY)
    }

    static func progressReport(
        _ app: Ghostty.App,
        target: ghostty_target_s,
        v: ghostty_action_progress_report_s) {
        guard let surfaceView = self.surfaceView(for: target) else { return }
        let config = app.config

        guard config.progressStyle else {
            Ghostty.logger.debug("progress_report action blocked by config")
            DispatchQueue.main.async {
                surfaceView.progressReport = nil
            }
            return
        }

        let progressReport = Ghostty.Action.ProgressReport(c: v)
        DispatchQueue.main.async {
            if progressReport.state == .remove {
                surfaceView.progressReport = nil
            } else {
                surfaceView.progressReport = progressReport
            }
        }
    }

    static func scrollbar(
        _ app: Ghostty.App,
        target: ghostty_target_s,
        v: ghostty_action_scrollbar_s) {
        guard let surfaceView = self.surfaceView(for: target) else { return }

        let scrollbar = Ghostty.Action.Scrollbar(c: v)
        surfaceView.updateScrollbar(scrollbar)
    }

    static func colorChange(
        _ app: Ghostty.App,
        target: ghostty_target_s,
        change: ghostty_action_color_change_s) {
            switch target.tag {
            case GHOSTTY_TARGET_APP:
                Ghostty.logger.warning("color change does nothing with an app target")
                return

            case GHOSTTY_TARGET_SURFACE:
                guard let surfaceView = self.surfaceUserdata(from: target.surface_userdata) else { return }
                surfaceView.acceptColorChange(Ghostty.Action.ColorChange(c: change))

            default:
                assertionFailure()
            }
    }
}
