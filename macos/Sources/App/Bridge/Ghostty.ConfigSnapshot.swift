import SwiftUI
import GhosttyKit

nonisolated extension ConfigurationStorage {
    var display: ghostty_config_view_s { allocation.display }
}

extension Ghostty {
    /// One immutable native projection of an effective configuration.
    /// No handles, borrowed strings or mutable core storage escape into this value.
    nonisolated struct ConfigSnapshot: Sendable {
        let loaded: Bool
        let errors: [String]
        let window: WindowConfig
        let bellFeatures: Config.BellFeatures
        let bellAudioPath: ConfigPath?
        let bellAudioVolume: Float
        let notifyOnCommandFinish: Config.NotifyOnCommandFinish
        let notifyOnCommandFinishAction: Config.NotifyOnCommandFinishAction
        let notifyOnCommandFinishAfter: Duration
        let splitPreserveZoom: Config.SplitPreserveZoom
        let inheritance: SurfaceConfiguration.Inheritance
        let initialWindow: Bool
        let shouldQuitAfterLastWindowClosed: Bool
        let title: String?
        let windowSaveState: String
        let windowNewTabPosition: String
        let windowDecorations: Bool
        let windowTheme: String?
        let dragHandle: Config.DragHandle
        let macosWindowButtons: MacOSWindowButtons
        let macosTitlebarStyle: Config.MacOSTitlebarStyle
        let macosTitlebarProxyIcon: MacOSTitlebarProxyIcon
        let macosDockDropBehavior: Config.MacDockDropBehavior
        let macosWindowShadow: Bool
        let macosHidden: Config.MacHidden
        let backgroundColor: Color
        let backgroundOpacity: Double
        let backgroundBlur: Config.BackgroundBlur
        let unfocusedSplitOpacity: Double
        let unfocusedSplitFill: Color
        let splitDividerColor: Color
        let quickTerminalPosition: QuickTerminalPosition
        let quickTerminalScreen: QuickTerminalScreen
        let quickTerminalAnimationDuration: Double
        let quickTerminalAutoHide: Bool
        let quickTerminalSpaceBehavior: QuickTerminalSpaceBehavior
        let quickTerminalSize: QuickTerminalSize
        let resizeOverlay: Config.ResizeOverlay
        let resizeOverlayPosition: Config.ResizeOverlayPosition
        let resizeOverlayDuration: UInt
        let undoTimeout: Duration
        let autoSecureInput: Bool
        let secureInputIndication: Bool
        let macosAppleScript: Bool
        let macosShortcuts: Config.MacShortcuts
        let abnormalCommandExitRuntime: Duration
        let scrollbar: Config.Scrollbar
        let commandPaletteEntries: [Ghostty.Command]
        let progressStyle: Bool

        @MainActor
        init(handle: ConfigHandle?) {
            self = withExtendedLifetime(handle) {
                Self(reader: Reader(view: handle?.storage.display), errors: handle?.errors ?? [])
            }
        }

        @MainActor
        private init(reader: Reader, errors: [String]) {
            inheritance = .init(font: reader.view?.inherit_font_size ?? true,
                                window: reader.view?.inherit_window_directory ?? true,
                                tab: reader.view?.inherit_tab_directory ?? true,
                                split: reader.view?.inherit_split_directory ?? true)
            loaded = reader.view != nil
            self.errors = errors
            window = reader.window
            bellFeatures = reader.bellFeatures
            bellAudioPath = reader.bellAudioPath
            bellAudioVolume = reader.bellAudioVolume
            notifyOnCommandFinish = reader.notifyOnCommandFinish
            notifyOnCommandFinishAction = reader.notifyOnCommandFinishAction
            notifyOnCommandFinishAfter = reader.notifyOnCommandFinishAfter
            splitPreserveZoom = reader.splitPreserveZoom
            initialWindow = reader.initialWindow
            shouldQuitAfterLastWindowClosed = reader.shouldQuitAfterLastWindowClosed
            title = reader.title
            windowSaveState = reader.windowSaveState
            windowNewTabPosition = reader.windowNewTabPosition
            windowDecorations = reader.windowDecorations
            windowTheme = reader.windowTheme
            dragHandle = reader.dragHandle
            macosWindowButtons = reader.macosWindowButtons
            macosTitlebarStyle = reader.macosTitlebarStyle
            macosTitlebarProxyIcon = reader.macosTitlebarProxyIcon
            macosDockDropBehavior = reader.macosDockDropBehavior
            macosWindowShadow = reader.macosWindowShadow
            macosHidden = reader.macosHidden
            backgroundColor = reader.backgroundColor
            backgroundOpacity = reader.backgroundOpacity
            backgroundBlur = reader.backgroundBlur
            unfocusedSplitOpacity = reader.unfocusedSplitOpacity
            unfocusedSplitFill = reader.unfocusedSplitFill
            splitDividerColor = reader.splitDividerColor
            quickTerminalPosition = reader.quickTerminalPosition
            quickTerminalScreen = reader.quickTerminalScreen
            quickTerminalAnimationDuration = reader.quickTerminalAnimationDuration
            quickTerminalAutoHide = reader.quickTerminalAutoHide
            quickTerminalSpaceBehavior = reader.quickTerminalSpaceBehavior
            quickTerminalSize = reader.quickTerminalSize
            resizeOverlay = reader.resizeOverlay
            resizeOverlayPosition = reader.resizeOverlayPosition
            resizeOverlayDuration = reader.resizeOverlayDuration
            undoTimeout = reader.undoTimeout
            autoSecureInput = reader.autoSecureInput
            secureInputIndication = reader.secureInputIndication
            macosAppleScript = reader.macosAppleScript
            macosShortcuts = reader.macosShortcuts
            abnormalCommandExitRuntime = reader.abnormalCommandExitRuntime
            scrollbar = reader.scrollbar
            commandPaletteEntries = loaded ? Ghostty.Command.builtIns : []
            progressStyle = reader.progressStyle
        }

        /// Temporary decoder borrowing core storage during native projection creation only.
        @MainActor struct Reader {
            let view: ghostty_config_view_s?

            private func string(_ pointer: UnsafePointer<CChar>?) -> String? {
                pointer.map { String(cString: $0) }
            }

            var window: WindowConfig {
                func position(_ field: ghostty_optional_position_s?) -> Int16? {
                    guard let field, field.present else { return nil }
                    return field.value
                }
                return WindowConfig(positionX: position(view?.window_position_x), positionY: position(view?.window_position_y),
                                    stepResize: view?.window_step_resize ?? true, focusFollowsMouse: view?.focus_follows_mouse ?? false,
                                    maximize: view?.maximize ?? true, titleFontFamily: windowTitleFontFamily)
            }

            var bellFeatures: Config.BellFeatures {
                guard let view else { return .defaultValue }
                return .init(rawValue: view.bell_features)
            }

            var bellAudioPath: ConfigPath? {
                guard let value = view?.bell_audio_path, let bytes = value.path else { return nil }
                let path = String(cString: bytes)
                return path.isEmpty ? nil : ConfigPath(path: path, optional: value.optional)
            }

            var bellAudioVolume: Float {
                Float(view?.bell_audio_volume ?? 0.5)
            }

            var notifyOnCommandFinish: Config.NotifyOnCommandFinish {
                guard let str = string(view?.notify_on_command_finish) else { return .never }
                return Config.NotifyOnCommandFinish(rawValue: str) ?? .never
            }

            var notifyOnCommandFinishAction: Config.NotifyOnCommandFinishAction {
                guard let view else { return .bell }
                return .init(rawValue: view.notify_on_command_finish_action)
            }

            var notifyOnCommandFinishAfter: Duration {
                .milliseconds(view?.notify_on_command_finish_after ?? 5000)
            }

            var splitPreserveZoom: Config.SplitPreserveZoom {
                guard let view else { return .init() }
                return .init(rawValue: view.split_preserve_zoom)
            }

            var initialWindow: Bool {
                view?.initial_window ?? true
            }

            var shouldQuitAfterLastWindowClosed: Bool {
                view?.quit_after_last_window_closed ?? true
            }

            var title: String? {
                string(view?.title)
            }

            var windowSaveState: String {
                string(view?.window_save_state) ?? ""
            }

            var windowNewTabPosition: String {
                string(view?.window_new_tab_position) ?? ""
            }

            var windowDecorations: Bool {
                view?.window_decoration != GHOSTTY_WINDOW_DECORATION_NONE
            }

            var windowTheme: String? {
                string(view?.window_theme)
            }

            var windowTitleFontFamily: String? {
                string(view?.window_title_font_family)
            }

            var dragHandle: Config.DragHandle {
                let defaultValue = Config.DragHandle.auto
                guard let str = string(view?.drag_handle) else { return defaultValue }
                return Config.DragHandle(rawValue: str) ?? defaultValue
            }

            var macosWindowButtons: MacOSWindowButtons {
                let defaultValue = MacOSWindowButtons.visible
                guard let str = string(view?.macos_window_buttons) else { return defaultValue }
                return MacOSWindowButtons(rawValue: str) ?? defaultValue
            }

            var macosTitlebarStyle: Config.MacOSTitlebarStyle {
                let defaultValue = Config.MacOSTitlebarStyle.hidden
                guard let str = string(view?.macos_titlebar_style) else { return defaultValue }
                return Config.MacOSTitlebarStyle(rawValue: str) ?? defaultValue
            }

            var macosTitlebarProxyIcon: MacOSTitlebarProxyIcon {
                let defaultValue = MacOSTitlebarProxyIcon.visible
                guard let str = string(view?.macos_titlebar_proxy_icon) else { return defaultValue }
                return MacOSTitlebarProxyIcon(rawValue: str) ?? defaultValue
            }

            var macosDockDropBehavior: Config.MacDockDropBehavior {
                let defaultValue = Config.MacDockDropBehavior.new_tab
                guard let str = string(view?.macos_dock_drop_behavior) else { return defaultValue }
                return Config.MacDockDropBehavior(rawValue: str) ?? defaultValue
            }

            var macosWindowShadow: Bool {
                view?.macos_window_shadow ?? false
            }

            var macosHidden: Config.MacHidden {
                guard let str = string(view?.macos_hidden) else { return .never }
                return Config.MacHidden(rawValue: str) ?? .never
            }

            private func color(_ v: ghostty_config_color_s) -> Color {
                Color(red: Double(v.r) / 255, green: Double(v.g) / 255, blue: Double(v.b) / 255)
            }

            var backgroundColor: Color {
                guard let view else { return Color(NSColor.windowBackgroundColor) }
                return color(view.background)
            }

            var backgroundOpacity: Double {
                view?.background_opacity ?? 1
            }

            var backgroundBlur: Config.BackgroundBlur {
                view.map { WindowBackgroundBlur(rawValue: $0.background_blur).effective } ?? .disabled
            }

            var unfocusedSplitOpacity: Double {
                view.map { 1 - $0.unfocused_split_opacity } ?? 1
            }

            var unfocusedSplitFill: Color {
                guard let view else { return .white }
                let fill = view.unfocused_split_fill
                return color(fill.present ? fill.value : view.background)
            }

            var splitDividerColor: Color {
                if let field = view?.split_divider_color, field.present { return color(field.value) }
                let background = NSColor(backgroundColor)
                return Color(background.darken(by: background.isLightColor ? 0.08 : 0.4))
            }

            var quickTerminalPosition: QuickTerminalPosition {
                guard let str = string(view?.quick_terminal_position) else { return .top }
                return QuickTerminalPosition(rawValue: str) ?? .top
            }

            var quickTerminalScreen: QuickTerminalScreen {
                guard let str = string(view?.quick_terminal_screen) else { return .main }
                return QuickTerminalScreen(fromGhosttyConfig: str) ?? .main
            }

            var quickTerminalAnimationDuration: Double {
                view?.quick_terminal_animation_duration ?? 0.2
            }

            var quickTerminalAutoHide: Bool {
                view?.quick_terminal_autohide ?? true
            }

            var quickTerminalSpaceBehavior: QuickTerminalSpaceBehavior {
                guard let str = string(view?.quick_terminal_space_behavior) else { return .move }
                return QuickTerminalSpaceBehavior(fromGhosttyConfig: str) ?? .move
            }

            var quickTerminalSize: QuickTerminalSize {
                guard let view else { return QuickTerminalSize() }
                return QuickTerminalSize(from: view.quick_terminal_size)
            }

            var resizeOverlay: Config.ResizeOverlay {
                guard let str = string(view?.resize_overlay) else { return .after_first }
                return Config.ResizeOverlay(rawValue: str) ?? .after_first
            }

            var resizeOverlayPosition: Config.ResizeOverlayPosition {
                let defaultValue = Config.ResizeOverlayPosition.center
                guard let str = string(view?.resize_overlay_position) else { return defaultValue }
                return Config.ResizeOverlayPosition(rawValue: str) ?? defaultValue
            }

            var resizeOverlayDuration: UInt {
                view?.resize_overlay_duration ?? 1000
            }

            var undoTimeout: Duration {
                .milliseconds(view?.undo_timeout ?? 5000)
            }

            var autoSecureInput: Bool {
                view?.macos_auto_secure_input ?? true
            }

            var secureInputIndication: Bool {
                view?.macos_secure_input_indication ?? true
            }

            var macosAppleScript: Bool {
                view?.macos_applescript ?? true
            }

            var macosShortcuts: Config.MacShortcuts {
                let defaultValue = Config.MacShortcuts.ask
                guard let str = string(view?.macos_shortcuts) else { return defaultValue }
                return Config.MacShortcuts(rawValue: str) ?? defaultValue
            }

            var abnormalCommandExitRuntime: Duration {
                .milliseconds(view?.abnormal_command_exit_runtime ?? 250)
            }

            var scrollbar: Config.Scrollbar {
                let defaultValue = Config.Scrollbar.system
                guard let str = string(view?.scrollbar) else { return defaultValue }
                return Config.Scrollbar(rawValue: str) ?? defaultValue
            }

            var progressStyle: Bool {
                view?.progress_style ?? true
            }
        }
    }
}
