import Cocoa
import SwiftUI

extension TerminalController {
    // MARK: Undo/Redo

    /// The state that we require to recreate a TerminalController from an undo.
    struct UndoState {
        let frame: NSRect
        let surfaceTree: SplitTree<TerminalRuntime.SurfaceView>
        let focusedSurface: UUID?
        let tabIndex: Int?
        weak var tabGroup: NSWindowTabGroup?
        let tabColor: TerminalTabColor
        let titleOverride: String?
        let isBackgroundOpaque: Bool
        let restorable: Bool
    }

    convenience init(_ mistty: TerminalRuntime.App, with undoState: UndoState) {
        self.init(mistty, withSurfaceTree: undoState.surfaceTree, restorable: undoState.restorable)
        isBackgroundOpaque = undoState.isBackgroundOpaque
        titleOverride = undoState.titleOverride

        // Restore placement while keeping the configured content size
        showWindow(nil)
        syncAppearance()
        if let window {
            window.setFrameOrigin(undoState.frame.origin)
            if let terminalWindow = window as? TerminalWindow {
                terminalWindow.tabColor = undoState.tabColor
            }

            // If we have a tab group and index, restore the tab to its original position
            if let tabGroup = undoState.tabGroup,
               let tabIndex = undoState.tabIndex {
                if tabIndex < tabGroup.windows.count {
                    // Find the window that is currently at that index
                    let currentWindow = tabGroup.windows[tabIndex]
                    currentWindow.addTabbedWindowSafely(window, ordered: .below)
                } else {
                    tabGroup.windows.last?.addTabbedWindowSafely(window, ordered: .above)
                }

                // Make it the key window
                window.makeKeyAndOrderFront(nil)
            }

            // Restore focus to the previously focused surface
            if let focusedUUID = undoState.focusedSurface,
               let focusTarget = surfaceTree.first(where: { $0.id == focusedUUID }) {
                restoreFocus(to: focusTarget)
            } else if let focusedSurface = surfaceTree.first {
                // No prior focused surface or we can't find it, let's focus
                // the first.
                restoreFocus(to: focusedSurface)
            }
        }
    }

    /// The current undo state for this controller
    var undoState: UndoState? {
        guard let window else { return nil }
        guard !surfaceTree.isEmpty else { return nil }
        return .init(
            frame: window.frame,
            surfaceTree: surfaceTree,
            focusedSurface: focusedSurface?.id,
            tabIndex: window.tabGroup?.windows.firstIndex(of: window),
            tabGroup: window.tabGroup,
            tabColor: (window as? TerminalWindow)?.tabColor ?? .none,
            titleOverride: titleOverride,
            isBackgroundOpaque: isBackgroundOpaque,
            restorable: restorable)
    }

    // MARK: - Window commands

    func moveTab(from target: TerminalRuntime.SurfaceView, by amount: Int) {
        guard target == self.focusedSurface else { return }
        guard let window = self.window else { return }

        guard amount != 0 else { return }

        // Determine our current selected index
        guard let windowController = window.windowController else { return }
        guard let tabGroup = windowController.window?.tabGroup else { return }
        guard let selectedWindow = tabGroup.selectedWindow else { return }
        let tabbedWindows = tabGroup.windows
        guard tabbedWindows.count > 0 else { return }
        guard let selectedIndex = tabbedWindows.firstIndex(where: { $0 == selectedWindow }) else { return }

        let finalIndex = TerminalRuntime.TabDestination.movedIndex(
            from: selectedIndex, by: amount, count: tabbedWindows.count)

        // If our index is the same we do nothing
        guard finalIndex != selectedIndex else { return }

        // Let AppKit reorder the existing group in one operation. Explicitly
        // removing the selected window first tears down a two-tab group's bar.
        tabGroup.insertWindow(selectedWindow, at: finalIndex)
        tabGroup.selectedWindow = selectedWindow
        selectedWindow.makeKey()
    }

    func gotoTab(from target: TerminalRuntime.SurfaceView, tab: TerminalRuntime.TabDestination) {
        guard target == self.focusedSurface else { return }
        guard let window = self.window else { return }

        guard let windowController = window.windowController else { return }
        guard let tabGroup = windowController.window?.tabGroup else { return }
        let tabbedWindows = tabGroup.windows

        // This will be the index we want to actual go to
        let finalIndex: Int

        switch tab {
        case .index(let index):
            guard index >= 1 else { return }
            finalIndex = min(index - 1, tabbedWindows.count - 1)
        case .last:
            finalIndex = tabbedWindows.count - 1
        case .previous, .next:
            guard let selectedWindow = tabGroup.selectedWindow,
                  let selectedIndex = tabbedWindows.firstIndex(of: selectedWindow),
                  !tabbedWindows.isEmpty else { return }
            let offset = tab == .previous ? -1 : 1
            finalIndex = (selectedIndex + offset + tabbedWindows.count) % tabbedWindows.count
        }

        guard finalIndex >= 0 else { return }
        let targetWindow = tabbedWindows[finalIndex]
        targetWindow.makeKeyAndOrderFront(nil)
    }

    struct DerivedConfig {
        let backgroundColor: Color
        let macosWindowButtons: TerminalRuntime.MacOSWindowButtons
        let macosTitlebarStyle: TerminalRuntime.Config.MacOSTitlebarStyle
        let windowPositionX: Int16?
        let windowPositionY: Int16?

        init() {
            self.backgroundColor = Color(NSColor.windowBackgroundColor)
            self.macosWindowButtons = .visible
            self.macosTitlebarStyle = .default
            self.windowPositionX = nil
            self.windowPositionY = nil
        }

        init(_ config: TerminalRuntime.ConfigSnapshot) {
            self.backgroundColor = config.backgroundColor
            self.macosWindowButtons = config.macosWindowButtons
            self.macosTitlebarStyle = config.macosTitlebarStyle
            self.windowPositionX = config.window.positionX
            self.windowPositionY = config.window.positionY
        }
    }
}

// MARK: NSMenuItemValidation

extension TerminalController {
    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(newTab(_:)), #selector(newWindowForTab(_:)):
            let available = TerminalWindow.canAddTab(to: window)
            item.toolTip = available ? nil : "Maximum 5 tabs per window"
            return available

        case #selector(closeTabsOnTheRight):
            guard let window, let tabGroup = window.tabGroup else { return false }
            guard let currentIndex = tabGroup.windows.firstIndex(of: window) else { return false }
            return tabGroup.windows.indices.contains { $0 > currentIndex }

        case #selector(returnToDefaultSize):
            return false

        default:
            return super.validateMenuItem(item)
        }
    }
}
