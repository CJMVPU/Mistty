import GhosttyKit

@MainActor extension Ghostty.Surface {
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
            } else { _ = deliverBinding(GHOSTTY_ACTION_NEW_WINDOW) }
            return true
        case .undo: return deliverBinding(GHOSTTY_ACTION_UNDO)
        case .redo: return deliverBinding(GHOSTTY_ACTION_REDO)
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
        case .copyTitleToClipboard: return deliverBinding(GHOSTTY_ACTION_COPY_TITLE_TO_CLIPBOARD)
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
            let target = command.kind == .promptTabTitle ? GHOSTTY_PROMPT_TITLE_TAB : GHOSTTY_PROMPT_TITLE_SURFACE
            return deliverBinding(GHOSTTY_ACTION_PROMPT_TITLE, .init(prompt_title: target))
        case .setSurfaceTitle, .setTabTitle, .setWindowTitle:
            let tag = command.kind == .setSurfaceTitle ? GHOSTTY_ACTION_SET_TITLE :
                (command.kind == .setTabTitle ? GHOSTTY_ACTION_SET_TAB_TITLE : GHOSTTY_ACTION_SET_WINDOW_TITLE)
            return command.string.withCString { deliverBinding(tag, .init(set_title: .init(title: $0))) }
        case .newTab: return deliverBinding(GHOSTTY_ACTION_NEW_TAB)
        case .closeTab: return deliverBinding(GHOSTTY_ACTION_CLOSE_TAB, .init(close_tab_mode: .init(rawValue: UInt32(value))))
        case .previousTab, .nextTab, .lastTab, .gotoTab:
            let tab: ghostty_action_goto_tab_e
            switch command.kind {
            case .previousTab: tab = GHOSTTY_GOTO_TAB_PREVIOUS
            case .nextTab: tab = GHOSTTY_GOTO_TAB_NEXT
            case .lastTab: tab = GHOSTTY_GOTO_TAB_LAST
            default:
                guard let index = Int32(exactly: value), index >= 0 else { return false }
                tab = .init(rawValue: index)
            }
            return deliverBinding(GHOSTTY_ACTION_GOTO_TAB, .init(goto_tab: tab))
        case .moveTab: return deliverBinding(GHOSTTY_ACTION_MOVE_TAB, .init(move_tab: .init(amount: value)))
        case .moveTabToNewWindow: return deliverBinding(GHOSTTY_ACTION_MOVE_TAB_TO_NEW_WINDOW)
        case .newSplit:
            let screen = context.status.pointee.layout.geometry.screen
            let direction = value == 4 ? (screen.width > screen.height ? GHOSTTY_SPLIT_DIRECTION_RIGHT : GHOSTTY_SPLIT_DIRECTION_DOWN) :
                ghostty_action_split_direction_e(rawValue: UInt32(value))
            return deliverBinding(GHOSTTY_ACTION_NEW_SPLIT, .init(new_split: direction))
        case .gotoSplit: return deliverBinding(GHOSTTY_ACTION_GOTO_SPLIT, .init(goto_split: .init(rawValue: UInt32(value))))
        case .gotoWindow: return deliverBinding(GHOSTTY_ACTION_GOTO_WINDOW, .init(goto_window: .init(rawValue: UInt32(value))))
        case .resizeSplit:
            let resize = ghostty_action_resize_split_s(amount: UInt16(value), direction: .init(rawValue: UInt32(command.option)))
            return deliverBinding(GHOSTTY_ACTION_RESIZE_SPLIT, .init(resize_split: resize))
        case .equalizeSplits: return deliverBinding(GHOSTTY_ACTION_EQUALIZE_SPLITS)
        case .toggleSplitZoom: return deliverBinding(GHOSTTY_ACTION_TOGGLE_SPLIT_ZOOM)
        case .resetWindowSize: return deliverBinding(GHOSTTY_ACTION_RESET_WINDOW_SIZE)
        case .toggleMaximize: return deliverBinding(GHOSTTY_ACTION_TOGGLE_MAXIMIZE)
        case .toggleFullscreen: return perform(.toggleFullscreen)
        case .toggleWindowFloatOnTop: return deliverBinding(GHOSTTY_ACTION_FLOAT_WINDOW, .init(float_window: GHOSTTY_FLOAT_WINDOW_TOGGLE))
        case .toggleSecureInput: return deliverBinding(GHOSTTY_ACTION_SECURE_INPUT, .init(secure_input: GHOSTTY_SECURE_INPUT_TOGGLE))
        case .toggleCommandPalette: return deliverBinding(GHOSTTY_ACTION_TOGGLE_COMMAND_PALETTE)
        case .toggleBackgroundOpacity: return deliverBinding(GHOSTTY_ACTION_TOGGLE_BACKGROUND_OPACITY)
        case .showOnScreenKeyboard: return deliverBinding(GHOSTTY_ACTION_SHOW_ON_SCREEN_KEYBOARD)
        case .closeSurface: requestClose(); return true
        case .closeWindow: return deliverBinding(GHOSTTY_ACTION_CLOSE_WINDOW)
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

    private func deliverBinding(_ tag: ghostty_action_tag_e, _ value: ghostty_action_u = .init()) -> Bool {
        let target = ghostty_target_s(tag: GHOSTTY_TARGET_SURFACE, target: .init(surface: unsafeCValue),
                                      surface_userdata: Unmanaged.passUnretained(callbackContext).toOpaque())
        return Ghostty.App.action(app, target: target, action: .init(tag: tag, action: value))
    }
}
