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
            } else { _ = deliverBinding(ActionKind.newWindow) }
            return true
        case .undo: return deliverBinding(ActionKind.undo)
        case .redo: return deliverBinding(ActionKind.redo)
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
        case .copyTitleToClipboard: return deliverBinding(ActionKind.copyTitleToClipboard)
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
            let target = command.kind == .promptTabTitle ? ActionPromptTitle.tab : ActionPromptTitle.surface
            return deliverBinding(ActionKind.promptTitle, .init(prompt_title: target))
        case .setSurfaceTitle, .setTabTitle, .setWindowTitle:
            let tag = command.kind == .setSurfaceTitle ? ActionKind.setTitle :
                (command.kind == .setTabTitle ? ActionKind.setTabTitle : ActionKind.setWindowTitle)
            return command.string.withCString { deliverBinding(tag, .init(set_title: .init(title: $0))) }
        case .newTab: return deliverBinding(ActionKind.newTab)
        case .closeTab: return deliverBinding(ActionKind.closeTab, .init(close_tab_mode: .init(rawValue: UInt32(value))))
        case .previousTab, .nextTab, .lastTab, .gotoTab:
            let tab: ActionGotoTab
            switch command.kind {
            case .previousTab: tab = ActionGotoTab.previous
            case .nextTab: tab = ActionGotoTab.next
            case .lastTab: tab = ActionGotoTab.last
            default:
                guard let index = Int32(exactly: value), index >= 0 else { return false }
                tab = .init(rawValue: index)
            }
            return deliverBinding(ActionKind.gotoTab, .init(goto_tab: tab))
        case .moveTab: return deliverBinding(ActionKind.moveTab, .init(move_tab: .init(amount: value)))
        case .moveTabToNewWindow: return deliverBinding(ActionKind.moveTabToNewWindow)
        case .newSplit:
            let screen = context.status.pointee.layout.geometry.screen
            let direction = value == 4 ? (screen.width > screen.height ? ActionSplitDirection.right : ActionSplitDirection.down) :
                ActionSplitDirection(rawValue: UInt32(value))
            return deliverBinding(ActionKind.newSplit, .init(new_split: direction))
        case .gotoSplit: return deliverBinding(ActionKind.gotoSplit, .init(goto_split: .init(rawValue: UInt32(value))))
        case .gotoWindow: return deliverBinding(ActionKind.gotoWindow, .init(goto_window: .init(rawValue: UInt32(value))))
        case .resizeSplit:
            let resize = ActionResizeSplit(amount: UInt16(value), direction: .init(rawValue: UInt32(command.option)))
            return deliverBinding(ActionKind.resizeSplit, .init(resize_split: resize))
        case .equalizeSplits: return deliverBinding(ActionKind.equalizeSplits)
        case .toggleSplitZoom: return deliverBinding(ActionKind.toggleSplitZoom)
        case .resetWindowSize: return deliverBinding(ActionKind.resetWindowSize)
        case .toggleMaximize: return deliverBinding(ActionKind.toggleMaximize)
        case .toggleFullscreen: return perform(.toggleFullscreen)
        case .toggleWindowFloatOnTop: return deliverBinding(ActionKind.floatWindow, .init(float_window: ActionFloatWindow.toggle))
        case .toggleSecureInput: return deliverBinding(ActionKind.secureInput, .init(secure_input: ActionSecureInput.toggle))
        case .toggleCommandPalette: return deliverBinding(ActionKind.toggleCommandPalette)
        case .toggleBackgroundOpacity: return deliverBinding(ActionKind.toggleBackgroundOpacity)
        case .showOnScreenKeyboard: return deliverBinding(ActionKind.showOnScreenKeyboard)
        case .closeSurface: requestClose(); return true
        case .closeWindow: return deliverBinding(ActionKind.closeWindow)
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

    private func deliverBinding(_ tag: ActionKind, _ value: ActionPayload = .init()) -> Bool {
        let target = ApplicationActionTarget(tag: TargetTag.surface, target: .init(surface: unsafeCValue),
                                      surface_userdata: Unmanaged.passUnretained(callbackContext).toOpaque())
        return TerminalRuntime.App.action(app, target: target, action: .init(tag: tag, action: value))
    }
}
