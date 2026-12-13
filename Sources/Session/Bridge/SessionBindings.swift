@MainActor extension TerminalRuntime.Surface {
    /// Configured shortcuts, broadcasts and command strings share this executor.
    func perform(binding command: BindingCommand) -> Bool {
        let context = callbackContext
        guard let worker = context.workers?.io else { return false }
        let value = command.value
        switch command.kind {
        case .ignore, .unbind: return true
        case .quit, .closeAllWindows, .checkForUpdates, .openConfig, .toggleVisibility, .toggleQuickTerminal:
            app.dispatchBinding(.init(command))
            return true
        case .newWindow:
            if !app.containsSession(context) {
                app.dispatchBinding(.init(command))
            } else { _ = deliverBinding(.newWindow) }
            return true
        case .undo: return deliverBinding(.undo)
        case .redo: return deliverBinding(.redo)
        case .csi, .esc, .text, .cursorKey:
            var bytes = command.text
            context.withGrid(demand: true) { grid in
                if command.kind == .cursorKey && grid.modes.pointee.enabled(.cursorKeys) { bytes = command.alternate }
                grid.textView().navigateViewport(.active, 0)
                return true
            }
            bytes.withUnsafeBufferPointer(sendBindingBytes)
            return true
        case .selectAll: return perform(.selectAll)
        case .copyUrlToClipboard: return context.copyPointerLink()
        case .copyTitleToClipboard: return deliverBinding(.copyTitleToClipboard)
        case .toggleMouseReporting:
            context.inputPolicy.reporting.toggle()
            return true
        case .copyToClipboard:
            guard let format = TerminalCopyFormat(rawValue: value) else { return false }
            return context.copySelection(format)
        case .pasteFromClipboard: return perform(.paste)
        case .pasteFromSelection: return perform(.pasteSelection)
        case .reset: return perform(.reset)
        case .toggleReadonly: return perform(.toggleReadonly)
        case .startSearch: return perform(.startSearch)
        case .searchSelection: return perform(.searchSelection)
        case .search: return search(command.string)
        case .endSearch: return endSearch()
        case .navigateSearch: return navigateSearch(value == 0 ? .previous : .next)
        case .scrollToSelection: return perform(.scrollToSelection)
        case .scrollToRow: return scroll(toRow: value < 0 ? Int.max : value)
        case .scrollToTop: return worker.enqueueNavigation(.top)
        case .scrollToBottom: return worker.enqueueNavigation(.bottom)
        case .jumpToPrompt: return worker.enqueueNavigation(.prompt(value))
        case .scrollPageLines: return worker.enqueueNavigation(.lines(value))
        case .scrollPageUp, .scrollPageDown, .scrollPageFractional:
            let fraction: Float = command.kind == .scrollPageFractional ? command.amount : (command.kind == .scrollPageUp ? -1 : 1)
            guard let delta = Int(exactly: (fraction * Float(size.rows)).rounded(.towardZero)) else { return false }
            return worker.enqueueNavigation(.lines(delta))
        case .clearScreen:
            guard let channel = context.sessionGrid, channel.read({ !channel.grid.textView().alternate }) else { return false }
            return worker.enqueueNavigation(.clearHistory)
        case .adjustSelection:
            guard let raw = UInt8(exactly: value), let direction = ScreenContentRows.Adjustment(rawValue: raw) else { return false }
            return context.withGrid(demand: true) { $0.adjustSelection(direction) }
        case .writeScreenFile, .writeScrollbackFile, .writeSelectionFile:
            let region: TerminalGrid.ExportRegion = command.kind == .writeScreenFile ? .screen :
                (command.kind == .writeSelectionFile ? .selection : .history)
            return exportSessionFile(context, region, command.option, UInt8(value))
        case .increaseFontSize: return changeFontSize(by: max(0, command.amount))
        case .decreaseFontSize: return changeFontSize(by: -max(0, command.amount))
        case .resetFontSize: return perform(.resetFontSize)
        case .setFontSize:
            return context.zoom(command: .absolute, amount: command.amount)
        case .promptSurfaceTitle, .promptTabTitle:
            return deliverBinding(.promptTitle(command.kind == .promptTabTitle ? .tab : .surface))
        case .setSurfaceTitle: return deliverBinding(.setTitle(command.string))
        case .setTabTitle: return deliverBinding(.setTabTitle(command.string))
        case .setWindowTitle: return deliverBinding(.setWindowTitle(command.string))
        case .newTab: return deliverBinding(.newTab)
        case .closeTab:
            guard let mode = ActionCloseTabMode(rawValue: value) else { return false }
            return deliverBinding(.closeTab(mode))
        case .previousTab: return deliverBinding(.gotoTab(.previous))
        case .nextTab: return deliverBinding(.gotoTab(.next))
        case .lastTab: return deliverBinding(.gotoTab(.last))
        case .gotoTab:
            guard value > 0, Int32(exactly: value) != nil else { return false }
            return deliverBinding(.gotoTab(.index(value)))
        case .moveTab: return deliverBinding(.moveTab(value))
        case .moveTabToNewWindow: return deliverBinding(.moveTabToNewWindow)
        case .newSplit:
            let direction: SplitTree<TerminalRuntime.SurfaceView>.NewDirection
            switch value {
            case 0: direction = .right
            case 1: direction = .down
            case 2: direction = .left
            case 3: direction = .up
            case 4:
                let screen = context.status.layout.geometry.screen
                direction = screen.width > screen.height ? .right : .down
            default: return false
            }
            return deliverBinding(.newSplit(direction))
        case .gotoSplit:
            guard let direction = TerminalRuntime.SplitFocusDirection(rawValue: value) else { return false }
            return deliverBinding(.gotoSplit(direction))
        case .gotoWindow:
            guard let direction = ActionGotoWindow(rawValue: value) else { return false }
            return deliverBinding(.gotoWindow(direction))
        case .resizeSplit:
            guard let amount = UInt16(exactly: value) else { return false }
            let direction: TerminalRuntime.SplitResizeDirection
            switch command.option {
            case 0: direction = .up
            case 1: direction = .down
            case 2: direction = .left
            case 3: direction = .right
            default: return false
            }
            return deliverBinding(.resizeSplit(direction, amount: amount))
        case .equalizeSplits: return deliverBinding(.equalizeSplits)
        case .toggleSplitZoom: return deliverBinding(.toggleSplitZoom)
        case .resetWindowSize: return deliverBinding(.resetWindowSize)
        case .toggleMaximize: return deliverBinding(.toggleMaximize)
        case .toggleFullscreen: return perform(.toggleFullscreen)
        case .toggleWindowFloatOnTop: return deliverBinding(.floatWindow(.toggle))
        case .toggleSecureInput: return deliverBinding(.secureInput(.toggle))
        case .toggleCommandPalette: return deliverBinding(.toggleCommandPalette)
        case .toggleBackgroundOpacity: return deliverBinding(.toggleBackgroundOpacity)
        case .showOnScreenKeyboard: return false // Legacy GTK binding, unavailable on macOS.
        case .closeSurface: requestClose(); return true
        case .closeWindow: return deliverBinding(.closeWindow)
        case .activateKeyTable, .activateKeyTableOnce: return activateTable(command.text, once: command.kind == .activateKeyTableOnce)
        case .deactivateKeyTable: return deactivateTables(all: false)
        case .deactivateAllKeyTables: return deactivateTables(all: true)
        case .endKeySequence: endSequence(flush: true); return true
        case .crash:
            switch value {
            case 0: fatalError("Requested main thread crash")
            case 1: return worker.enqueueCrash()
            default:
                context.postRenderer(.crash)
                context.wakeRenderer()
                return true
            }
        }
    }

    private func deliverBinding(_ action: ApplicationAction) -> Bool {
        let target = ApplicationActionTarget(callbackContext)
        return TerminalRuntime.App.action(app, target: target, action: action)
    }
}
