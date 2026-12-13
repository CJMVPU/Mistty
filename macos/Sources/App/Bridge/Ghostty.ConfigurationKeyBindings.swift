import Darwin
import Foundation
import GhosttyKit

/// All bytes are owned. A chain can replace its source configuration or
/// remove its initiating pane while the remaining commands are dispatched.
nonisolated struct BindingCommand {
    enum Kind: String {
        case ignore
        case unbind
        case csi
        case esc
        case text
        case cursorKey = "cursor_key"
        case reset
        case copyToClipboard = "copy_to_clipboard"
        case pasteFromClipboard = "paste_from_clipboard"
        case pasteFromSelection = "paste_from_selection"
        case copyUrlToClipboard = "copy_url_to_clipboard"
        case copyTitleToClipboard = "copy_title_to_clipboard"
        case increaseFontSize = "increase_font_size"
        case decreaseFontSize = "decrease_font_size"
        case resetFontSize = "reset_font_size"
        case setFontSize = "set_font_size"
        case search
        case searchSelection = "search_selection"
        case navigateSearch = "navigate_search"
        case startSearch = "start_search"
        case endSearch = "end_search"
        case clearScreen = "clear_screen"
        case selectAll = "select_all"
        case scrollToTop = "scroll_to_top"
        case scrollToBottom = "scroll_to_bottom"
        case scrollToSelection = "scroll_to_selection"
        case scrollToRow = "scroll_to_row"
        case scrollPageUp = "scroll_page_up"
        case scrollPageDown = "scroll_page_down"
        case scrollPageFractional = "scroll_page_fractional"
        case scrollPageLines = "scroll_page_lines"
        case adjustSelection = "adjust_selection"
        case jumpToPrompt = "jump_to_prompt"
        case writeScrollbackFile = "write_scrollback_file"
        case writeScreenFile = "write_screen_file"
        case writeSelectionFile = "write_selection_file"
        case newWindow = "new_window"
        case newTab = "new_tab"
        case previousTab = "previous_tab"
        case nextTab = "next_tab"
        case lastTab = "last_tab"
        case gotoTab = "goto_tab"
        case moveTab = "move_tab"
        case moveTabToNewWindow = "move_tab_to_new_window"
        case promptSurfaceTitle = "prompt_surface_title"
        case promptTabTitle = "prompt_tab_title"
        case setSurfaceTitle = "set_surface_title"
        case setTabTitle = "set_tab_title"
        case setWindowTitle = "set_window_title"
        case newSplit = "new_split"
        case gotoSplit = "goto_split"
        case gotoWindow = "goto_window"
        case toggleSplitZoom = "toggle_split_zoom"
        case toggleReadonly = "toggle_readonly"
        case resizeSplit = "resize_split"
        case equalizeSplits = "equalize_splits"
        case resetWindowSize = "reset_window_size"
        case showOnScreenKeyboard = "show_on_screen_keyboard"
        case openConfig = "open_config"
        case closeSurface = "close_surface"
        case closeTab = "close_tab"
        case closeWindow = "close_window"
        case closeAllWindows = "close_all_windows"
        case toggleMaximize = "toggle_maximize"
        case toggleFullscreen = "toggle_fullscreen"
        case toggleWindowFloatOnTop = "toggle_window_float_on_top"
        case toggleSecureInput = "toggle_secure_input"
        case toggleMouseReporting = "toggle_mouse_reporting"
        case toggleCommandPalette = "toggle_command_palette"
        case toggleQuickTerminal = "toggle_quick_terminal"
        case toggleVisibility = "toggle_visibility"
        case toggleBackgroundOpacity = "toggle_background_opacity"
        case checkForUpdates = "check_for_updates"
        case undo
        case redo
        case endKeySequence = "end_key_sequence"
        case activateKeyTable = "activate_key_table"
        case activateKeyTableOnce = "activate_key_table_once"
        case deactivateKeyTable = "deactivate_key_table"
        case deactivateAllKeyTables = "deactivate_all_key_tables"
        case quit
        case crash
    }

    let kind: Kind
    let text: [UInt8]
    let alternate: [UInt8]
    let value: Int
    let amount: Float
    let option: UInt8

    var string: String { String(bytes: text, encoding: .utf8) ?? "" }
    var closesPane: Bool { kind == .closeSurface || kind == .closeWindow || kind == .closeTab }
}

/// The parser walks parents before children. Build a shared immutable tree
/// once, with a separate reverse index for menu accelerators.
nonisolated final class ConfigurationKeyBindings {
    enum Action {
        case application(ghostty_action_tag_e), surface(BindingCommand), ignore

        init(_ command: BindingCommand) {
            switch command.kind {
            case .ignore, .unbind: self = .ignore
            case .quit: self = .application(GHOSTTY_ACTION_QUIT)
            case .newWindow: self = .application(GHOSTTY_ACTION_NEW_WINDOW)
            case .openConfig: self = .application(GHOSTTY_ACTION_OPEN_CONFIG)
            case .closeAllWindows: self = .application(GHOSTTY_ACTION_CLOSE_ALL_WINDOWS)
            case .toggleQuickTerminal: self = .application(GHOSTTY_ACTION_TOGGLE_QUICK_TERMINAL)
            case .toggleVisibility: self = .application(GHOSTTY_ACTION_TOGGLE_VISIBILITY)
            case .checkForUpdates: self = .application(GHOSTTY_ACTION_CHECK_FOR_UPDATES)
            case .undo: self = .application(GHOSTTY_ACTION_UNDO)
            case .redo: self = .application(GHOSTTY_ACTION_REDO)
            default: self = .surface(command)
            }
        }
    }

    final class Entry {
        let trigger: ghostty_input_trigger_s
        let flags: Ghostty.Input.BindingFlags
        var actions: [BindingCommand] = []
        var branch: NativeBindingSet.Node?
        var child: Table? { branch?.table }
        var names: [[UInt8]] = []
        var ignores: Bool { actions.contains { $0.kind == .ignore } }

        init(_ trigger: ghostty_input_trigger_s, flags: UInt8) {
            self.trigger = trigger
            self.flags = .init(rawValue: UInt32(flags))
        }
    }

    final class Table {
        var entries: [BindingChildren.Key: Entry] = [:]
    }

    let root: Table
    let tables: [[UInt8]: Table]
    private let shortcuts: BindingChildren
    let hasGlobal: Bool

    init(_ storage: ConfigurationStorage) {
        let bindings = NativeBindingSet.read(storage.value)
        root = bindings.root.table
        tables = bindings.tables.mapValues(\.table)
        shortcuts = bindings.root.index
        hasGlobal = root.entries.values.contains { $0.flags.contains(.global) }
    }

    func parse(_ action: String) -> BindingCommand? {
        ParsedBindingAction(Array(action.utf8))?.command
    }

    func catchAll(in table: Table) -> Entry? {
        table.entries[.init(tag: GHOSTTY_TRIGGER_CATCH_ALL, key: 0, mods: 0, fold: NativeBindingSet.fold)]
    }

    func lookup(_ event: ghostty_input_key_s, in table: Table) -> Entry? {
        guard event.action == GHOSTTY_ACTION_PRESS || event.action == GHOSTTY_ACTION_REPEAT else { return nil }
        let text = UnsafeBufferPointer<UInt8>(start: event.text.map { UnsafeRawPointer($0).assumingMemoryBound(to: UInt8.self) },
                                               count: event.text.map { strnlen($0, 5) } ?? 0)
        return BindingKeyMatch.first(physical: event.physical_key.rawValue, text: text,
                                     unshifted: event.unshifted_codepoint, modifiers: event.mods.rawValue) { tag, code, mods in
            table.entries[.init(tag: tag, key: code, mods: mods, fold: NativeBindingSet.fold)]
        }
    }

    func matches(_ event: ghostty_input_key_s) -> Bool { lookup(event, in: root) != nil }

    func dispatch(_ event: ghostty_input_key_s, focused: Bool, perform: (Action) -> Void) -> Bool {
        guard let entry = lookup(event, in: root), !entry.actions.isEmpty else { return false }
        if !entry.flags.contains(.global) {
            guard focused else { return false }
            for command in entry.actions {
                if case .surface = Action(command) { return false }
            }
        }
        for command in entry.actions { perform(Action(command)) }
        return true
    }

    func trigger(for action: String) -> ghostty_input_trigger_s {
        let key = Array(action.utf8)
        guard !key.isEmpty else { return .init() }
        if let direct = shortcuts.shortcut(key) { return direct }
        let canonical = ParsedBindingAction(key)?.canonical
        return canonical.flatMap(shortcuts.shortcut) ?? .init()
    }
}
