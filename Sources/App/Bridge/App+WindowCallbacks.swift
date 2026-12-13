import SwiftUI
import UniformTypeIdentifiers
import UserNotifications
import AppKit

extension TerminalRuntime.App {
    static func undo(_ app: TerminalRuntime.App, target: ApplicationActionTarget) -> Bool {
        let undoManager: UndoManager?
        switch target.tag {
        case TargetTag.app:
            undoManager = app.undoManager

        case TargetTag.surface:
            guard let surfaceView = self.surfaceUserdata(from: target.surface_userdata) else { return false }
            undoManager = surfaceView.windowRegistry.owner(of: surfaceView)?.undoManager

        default:
            assertionFailure()
            return false
        }

        guard let undoManager, undoManager.canUndo else { return false }
        undoManager.undo()
        return true
    }

    static func redo(_ app: TerminalRuntime.App, target: ApplicationActionTarget) -> Bool {
        let undoManager: UndoManager?
        switch target.tag {
        case TargetTag.app:
            undoManager = app.undoManager

        case TargetTag.surface:
            guard let surfaceView = self.surfaceUserdata(from: target.surface_userdata) else { return false }
            undoManager = surfaceView.windowRegistry.owner(of: surfaceView)?.undoManager

        default:
            assertionFailure()
            return false
        }

        guard let undoManager, undoManager.canRedo else { return false }
        undoManager.redo()
        return true
    }

    static func newWindow(_ app: TerminalRuntime.App, target: ApplicationActionTarget) {
        switch target.tag {
        case TargetTag.app:
            _ = TerminalController.newWindow(app)
        case TargetTag.surface:
            guard let surface = surfaceContext(from: target.surface_userdata)?.surface else { return }
            let config = TerminalRuntime.SurfaceConfiguration(inheriting: surface, context: SurfaceContext.window,
                                                      policy: app.config.snapshot.inheritance)
            _ = TerminalController.newWindow(app, withBaseConfig: config)
        default:
            assertionFailure()
        }
    }

    static func newTab(_ app: TerminalRuntime.App, target: ApplicationActionTarget) {
        switch target.tag {
        case TargetTag.app:
            return

        case TargetTag.surface:
            guard let surfaceView = self.surfaceUserdata(from: target.surface_userdata) else { return }
            surfaceView.windowRegistry.owner(of: surfaceView)?.requestNewTab(from: surfaceView)

        default:
            assertionFailure()
        }
    }

    static func newSplit(
        _ app: TerminalRuntime.App,
        target: ApplicationActionTarget,
        direction: ActionSplitDirection) {
        switch target.tag {
        case TargetTag.app:
            // New split does nothing with an app target
            TerminalRuntime.logger.warning("new split does nothing with an app target")
            return

        case TargetTag.surface:
            guard let surfaceView = self.surfaceUserdata(from: target.surface_userdata) else { return }

            let splitDirection: SplitTree<TerminalRuntime.SurfaceView>.NewDirection
            switch direction {
            case ActionSplitDirection.right: splitDirection = .right
            case ActionSplitDirection.left: splitDirection = .left
            case ActionSplitDirection.down: splitDirection = .down
            case ActionSplitDirection.up: splitDirection = .up
            default: return
            }
            surfaceView.split(splitDirection)

        default:
            assertionFailure()
        }
    }

    static func presentTerminal(
        _ app: TerminalRuntime.App,
        target: ApplicationActionTarget
    ) -> Bool {
        switch target.tag {
        case TargetTag.app:
            return false

        case TargetTag.surface:
            guard let surfaceView = self.surfaceUserdata(from: target.surface_userdata) else { return false }

            guard let controller = surfaceView.windowRegistry.owner(of: surfaceView) else { return false }
            controller.presentTerminal(surfaceView)
            return true

        default:
            assertionFailure()
            return false
        }
    }

    static func closeTab(_ app: TerminalRuntime.App, target: ApplicationActionTarget, mode: ActionCloseTabMode) {
        guard let surfaceView = self.surfaceView(for: target) else { return }

        switch mode {
        case ActionCloseTabMode.this:
            (surfaceView.windowRegistry.owner(of: surfaceView) as? TerminalController)?.closeTab(surfaceView)
            return

        case ActionCloseTabMode.other:
            (surfaceView.windowRegistry.owner(of: surfaceView) as? TerminalController)?.closeOtherTabs(surfaceView)
            return

        case ActionCloseTabMode.right:
            (surfaceView.windowRegistry.owner(of: surfaceView) as? TerminalController)?.closeTabsOnTheRight(surfaceView)
            return

        default:
            assertionFailure()
        }
    }

    static func closeWindow(_ app: TerminalRuntime.App, target: ApplicationActionTarget) {
        guard let surfaceView = self.surfaceView(for: target) else { return }

        surfaceView.windowRegistry.owner(of: surfaceView)?.closeWindow(surfaceView)
    }

    static func closeAllWindows(_ app: TerminalRuntime.App, target: ApplicationActionTarget) {
        TerminalController.closeAllWindows(app)
    }

    static func toggleCommandPalette(
        _ app: TerminalRuntime.App,
        target: ApplicationActionTarget) {
        guard let surfaceView = self.surfaceView(for: target) else { return }
        surfaceView.windowRegistry.owner(of: surfaceView)?.toggleCommandPalette(from: surfaceView)
    }

    static func toggleMaximize(
        _ app: TerminalRuntime.App,
        target: ApplicationActionTarget
    ) {
        guard let surfaceView = self.surfaceView(for: target) else { return }
        surfaceView.windowRegistry.owner(of: surfaceView)?.toggleMaximize(from: surfaceView)
    }

    static func toggleVisibility(
        _ app: TerminalRuntime.App,
        target: ApplicationActionTarget
    ) {
        guard let appDelegate = app.delegate as? AppDelegate else { return }
        appDelegate.toggleVisibility(self)
    }

    static func ringBell(
        _ app: TerminalRuntime.App,
        target: ApplicationActionTarget) {
        switch target.tag {
        case TargetTag.app:
            // Technically we could still request app attention here but there
            // are no known cases where the bell is rang with an app target so
            // I think its better to warn.
            TerminalRuntime.logger.warning("ring bell does nothing with an app target")
            return

        case TargetTag.surface:
            guard let context = surfaceContext(from: target.surface_userdata), context.admitBell() else { return }
            context.view?.ringBell()

        default:
            assertionFailure()
        }
    }

    static func moveTab(
        _ app: TerminalRuntime.App,
        target: ApplicationActionTarget,
        move: ActionMoveTab) -> Bool {
            switch target.tag {
            case TargetTag.app:
                TerminalRuntime.logger.warning("move tab does nothing with an app target")
                return false

            case TargetTag.surface:
                guard let surfaceView = self.surfaceUserdata(from: target.surface_userdata) else { return false }

                // See gotoTab for notes on this check.
                guard (surfaceView.window?.tabGroup?.windows.count ?? 0) > 1 else { return false }

                guard let controller = surfaceView.windowRegistry.owner(of: surfaceView) as? TerminalController else { return false }
                controller.moveTab(from: surfaceView, action: TerminalRuntime.Action.MoveTab(c: move))

            default:
                assertionFailure()
            }

            return true
    }

    static func moveTabToNewWindow(
        _ app: TerminalRuntime.App,
        target: ApplicationActionTarget) -> Bool {
            switch target.tag {
            case TargetTag.app:
                TerminalRuntime.logger.warning("move tab to new window does nothing with an app target")
                return false

            case TargetTag.surface:
                guard let surfaceView = self.surfaceUserdata(from: target.surface_userdata) else { return false }

                // See gotoTab for notes on this check. A lone tab is already
                // a window of its own, so there is nothing to move.
                guard (surfaceView.window?.tabGroup?.windows.count ?? 0) > 1 else { return false }

                surfaceView.window?.moveTabToNewWindow(nil)

            default:
                assertionFailure()
            }

            return true
    }

    static func gotoTab(
        _ app: TerminalRuntime.App,
        target: ApplicationActionTarget,
        tab: ActionGotoTab) -> Bool {
            switch target.tag {
            case TargetTag.app:
                TerminalRuntime.logger.warning("goto tab does nothing with an app target")
                return false

            case TargetTag.surface:
                guard let surfaceView = self.surfaceUserdata(from: target.surface_userdata) else { return false }

                // Similar to goto_split (see comment there) about our performability,
                // we should make this more accurate later.
                guard (surfaceView.window?.tabGroup?.windows.count ?? 0) > 1 else { return false }

                guard let controller = surfaceView.windowRegistry.owner(of: surfaceView) as? TerminalController else { return false }
                if let destination = TerminalRuntime.TabDestination(coreValue: tab) {
                    controller.gotoTab(from: surfaceView, tab: destination)
                }

            default:
                assertionFailure()
            }

            return true
    }

    static func gotoSplit(
        _ app: TerminalRuntime.App,
        target: ApplicationActionTarget,
        direction: ActionGotoSplit) -> Bool {
            switch target.tag {
            case TargetTag.app:
                TerminalRuntime.logger.warning("goto split does nothing with an app target")
                return false

            case TargetTag.surface:
                guard let surfaceView = self.surfaceUserdata(from: target.surface_userdata) else { return false }
                guard let controller = surfaceView.windowRegistry.owner(of: surfaceView) else { return false }

                // If the window has no splits, the action is not performable
                guard controller.surfaceTree.isSplit else { return false }

                // Convert the C API direction to our Swift type
                guard let splitDirection = TerminalRuntime.SplitFocusDirection.from(direction: direction) else { return false }

                // Find the current node in the tree
                guard let targetNode = controller.surfaceTree.root?.node(view: surfaceView) else { return false }

                // Check if a split actually exists in the target direction before
                // returning true. This ensures performable keybinds only consume
                // the key event when we actually perform navigation.
                let focusDirection: SplitTree<TerminalRuntime.SurfaceView>.FocusDirection = splitDirection.toSplitTreeFocusDirection()
                guard controller.surfaceTree.focusTarget(for: focusDirection, from: targetNode) != nil else {
                    return false
                }

                // We have a valid target, perform the navigation.
                controller.focusSplit(from: surfaceView, direction: splitDirection)

                return true

            default:
                assertionFailure()
                return false
            }
    }

    static func gotoWindow(
        _ app: TerminalRuntime.App,
        target: ApplicationActionTarget,
        direction: ActionGotoWindow
    ) -> Bool {
        // Collect candidate windows: visible terminal windows that are either
        // standalone or the currently selected tab in their tab group. This
        // treats each native tab group as a single "window" for navigation
        // purposes, since goto_tab handles per-tab navigation.
        let candidates = app.windowRegistry.windowControllers.compactMap(\.window).filter { window in
            guard window.isVisible, !window.isMiniaturized else { return false }
            // For native tabs, only include the selected tab in each group
            if let group = window.tabGroup, group.selectedWindow !== window {
                return false
            }
            return true
        }

        // Need at least two windows to navigate between
        guard candidates.count > 1 else { return false }

        // Find starting index from the current key/main window
        let startIndex = candidates.firstIndex(where: { $0.isKeyWindow })
            ?? candidates.firstIndex(where: { $0.isMainWindow })
            ?? 0

        let step: Int
        switch direction {
        case ActionGotoWindow.next:
            step = 1
        case ActionGotoWindow.previous:
            step = -1
        default:
            return false
        }

        // Iterate with wrap-around until we find a valid window or return to start
        let count = candidates.count
        var index = (startIndex + step + count) % count

        while index != startIndex {
            let candidate = candidates[index]
            if candidate.isVisible, !candidate.isMiniaturized {
                candidate.makeKeyAndOrderFront(nil)
                // Also focus the terminal surface within the window
                if let controller = candidate.windowController as? BaseTerminalController,
                   let surface = controller.focusedSurface {
                    TerminalRuntime.moveFocus(to: surface)
                }
                return true
            }
            index = (index + step + count) % count
        }

        return false
    }

    static func resizeSplit(
        _ app: TerminalRuntime.App,
        target: ApplicationActionTarget,
        resize: ActionResizeSplit) -> Bool {
            switch target.tag {
            case TargetTag.app:
                TerminalRuntime.logger.warning("resize split does nothing with an app target")
                return false

            case TargetTag.surface:
                guard let surfaceView = self.surfaceUserdata(from: target.surface_userdata) else { return false }
                guard let controller = surfaceView.windowRegistry.owner(of: surfaceView) else { return false }

                // If the window has no splits, the action is not performable
                guard controller.surfaceTree.isSplit else { return false }

                guard let resizeDirection = TerminalRuntime.SplitResizeDirection.from(direction: resize.direction) else { return false }
                controller.resizeSplit(from: surfaceView, direction: resizeDirection, amount: resize.amount)
                return true

            default:
                assertionFailure()
                return false
            }
    }

    static func equalizeSplits(
        _ app: TerminalRuntime.App,
        target: ApplicationActionTarget) {
        guard let surfaceView = self.surfaceView(for: target) else { return }
        surfaceView.windowRegistry.owner(of: surfaceView)?.equalizeSplits(from: surfaceView)
    }

    static func toggleSplitZoom(
        _ app: TerminalRuntime.App,
        target: ApplicationActionTarget) -> Bool {
        guard let surfaceView = self.surfaceView(for: target) else { return false }
        guard let controller = surfaceView.windowRegistry.owner(of: surfaceView) else { return false }

        // If the window has no splits, the action is not performable
        guard controller.surfaceTree.isSplit else { return false }

        controller.toggleSplitZoom(on: surfaceView)
        return true
    }

    static func toggleFloatWindow(
        _ app: TerminalRuntime.App,
        target: ApplicationActionTarget,
        mode mode_raw: ActionFloatWindow
    ) {
        guard let mode = TerminalRuntime.SetFloatWIndow.from(mode_raw) else { return }

        guard let surfaceView = self.surfaceView(for: target) else { return }
        guard let window = surfaceView.window as? TerminalWindow else { return }

        switch mode {
        case .on:
            window.level = .floating

        case .off:
            window.level = .normal

        case .toggle:
            window.level = window.level == .floating ? .normal : .floating
        }

        if let appDelegate = app.delegate as? AppDelegate {
            appDelegate.syncFloatOnTopMenu(window)
        }
    }

    static func toggleBackgroundOpacity(
        _ app: TerminalRuntime.App,
        target: ApplicationActionTarget
    ) {
        switch target.tag {
        case TargetTag.app:
            TerminalRuntime.logger.warning("toggle background opacity does nothing with an app target")
            return

        case TargetTag.surface:
            guard let surfaceView = self.surfaceUserdata(from: target.surface_userdata),
                let controller = surfaceView.windowRegistry.owner(of: surfaceView) else { return }

            controller.toggleBackgroundOpacity()

        default:
            assertionFailure()
        }
    }

    static func toggleSecureInput(
        _ app: TerminalRuntime.App,
        target: ApplicationActionTarget,
        mode mode_raw: ActionSecureInput
    ) {
        guard let mode = TerminalRuntime.SetSecureInput.from(mode_raw) else { return }

        switch target.tag {
        case TargetTag.app:
            guard let appDelegate = app.delegate as? AppDelegate else { return }
            appDelegate.setSecureInput(mode)

        case TargetTag.surface:
            guard let surfaceView = self.surfaceUserdata(from: target.surface_userdata) else { return }
            guard app.config.autoSecureInput else { return }

            switch mode {
            case .on:
                surfaceView.passwordInput = true

            case .off:
                surfaceView.passwordInput = false

            case .toggle:
                surfaceView.passwordInput = !surfaceView.passwordInput
            }

        default:
            assertionFailure()
        }
    }

    static func toggleQuickTerminal(
        _ app: TerminalRuntime.App,
        target: ApplicationActionTarget
    ) {
        guard let appDelegate = app.delegate as? AppDelegate else { return }
        appDelegate.toggleQuickTerminal(self)
    }

}
