import AppKit
import SwiftUI

nonisolated extension ConfigurationStorage {
    var display: TerminalRuntime.ConfigSnapshot { allocation.display }
}

nonisolated extension ConfigurationDisplay {
    private static func swiftUIColor(_ color: ConfigColor) -> Color {
        Color(red: Double(color.r) / 255, green: Double(color.g) / 255, blue: Double(color.b) / 255)
    }

    private static func defaultSplitDividerColor(for backgroundColor: Color) -> Color {
        let background = NSColor(backgroundColor)
        return Color(background.darken(by: background.isLightColor ? 0.08 : 0.4))
    }

    func readSnapshot() -> TerminalRuntime.ConfigSnapshot {
        let backgroundRGB = colorValue("background")
        let backgroundColor = Self.swiftUIColor(backgroundRGB)
        let unfocusedSplitFill = Self.swiftUIColor(optionalColor("unfocused-split-fill") ?? backgroundRGB)
        let splitDividerColor = optionalColor("split-divider-color").map(Self.swiftUIColor)
            ?? Self.defaultSplitDividerColor(for: backgroundColor)
        let decoration = WindowDecoration(rawValue: UInt32(config["window-decoration"])) ?? .auto
        return TerminalRuntime.ConfigSnapshot(
            loaded: true,
            errors: [],
            window: TerminalRuntime.WindowConfig(
                positionX: position("window-position-x"),
                positionY: position("window-position-y"),
                stepResize: flag("window-step-resize"),
                focusFollowsMouse: flag("focus-follows-mouse"),
                maximize: flag("maximize"),
                titleFontFamily: text("window-title-font-family")
            ),
            bellFeatures: .init(rawValue: UInt32(bits("bell-features"))),
            bellAudioPath: path("bell-audio-path"),
            bellAudioVolume: Float(Double(bitPattern: bits("bell-audio-volume"))),
            notifyOnCommandFinish: text("notify-on-command-finish").flatMap(TerminalRuntime.Config.NotifyOnCommandFinish.init(rawValue:)) ?? .never,
            notifyOnCommandFinishAction: .init(rawValue: UInt32(bits("notify-on-command-finish-action"))),
            notifyOnCommandFinishAfter: .milliseconds(milliseconds("notify-on-command-finish-after")),
            splitPreserveZoom: .init(rawValue: UInt32(bits("split-preserve-zoom"))),
            inheritance: .init(
                font: flag("window-inherit-font-size"),
                window: flag("window-inherit-working-directory"),
                tab: flag("tab-inherit-working-directory"),
                split: flag("split-inherit-working-directory")
            ),
            initialWindow: flag("initial-window"),
            shouldQuitAfterLastWindowClosed: flag("quit-after-last-window-closed"),
            title: text("title"),
            windowSaveState: text("window-save-state") ?? "",
            windowNewTabPosition: text("window-new-tab-position") ?? "",
            windowDecorations: decoration != .none,
            windowTheme: text("window-theme"),
            dragHandle: text("drag-handle").flatMap(TerminalRuntime.Config.DragHandle.init(rawValue:)) ?? .auto,
            macosWindowButtons: text("macos-window-buttons").flatMap(TerminalRuntime.MacOSWindowButtons.init(rawValue:)) ?? .visible,
            macosTitlebarStyle: text("macos-titlebar-style").flatMap(TerminalRuntime.Config.MacOSTitlebarStyle.init(rawValue:)) ?? .hidden,
            macosTitlebarProxyIcon: text("macos-titlebar-proxy-icon").flatMap(TerminalRuntime.MacOSTitlebarProxyIcon.init(rawValue:)) ?? .visible,
            macosDockDropBehavior: text("macos-dock-drop-behavior").flatMap(TerminalRuntime.Config.MacDockDropBehavior.init(rawValue:)) ?? .new_tab,
            macosWindowShadow: flag("macos-window-shadow"),
            macosHidden: text("macos-hidden").flatMap(TerminalRuntime.Config.MacHidden.init(rawValue:)) ?? .never,
            backgroundColor: backgroundColor,
            backgroundOpacity: Double(bitPattern: bits("background-opacity")),
            backgroundBlur: WindowBackgroundBlur(rawValue: Int16(truncatingIfNeeded: bits("background-blur"))).effective,
            unfocusedSplitOpacity: 1 - Double(bitPattern: bits("unfocused-split-opacity")),
            unfocusedSplitFill: unfocusedSplitFill,
            splitDividerColor: splitDividerColor,
            quickTerminalPosition: text("quick-terminal-position").flatMap(QuickTerminalPosition.init(rawValue:)) ?? .top,
            quickTerminalScreen: text("quick-terminal-screen").flatMap(QuickTerminalScreen.init(fromTerminalConfig:)) ?? .main,
            quickTerminalAnimationDuration: Double(bitPattern: bits("quick-terminal-animation-duration")),
            quickTerminalAutoHide: flag("quick-terminal-autohide"),
            quickTerminalSpaceBehavior: text("quick-terminal-space-behavior").flatMap(QuickTerminalSpaceBehavior.init(fromTerminalConfig:)) ?? .move,
            quickTerminalSize: config.quickSize,
            resizeOverlay: text("resize-overlay").flatMap(TerminalRuntime.Config.ResizeOverlay.init(rawValue:)) ?? .after_first,
            resizeOverlayPosition: text("resize-overlay-position").flatMap(TerminalRuntime.Config.ResizeOverlayPosition.init(rawValue:)) ?? .center,
            resizeOverlayDuration: milliseconds("resize-overlay-duration"),
            undoTimeout: .milliseconds(milliseconds("undo-timeout")),
            autoSecureInput: flag("macos-auto-secure-input"),
            secureInputIndication: flag("macos-secure-input-indication"),
            macosAppleScript: flag("macos-applescript"),
            macosShortcuts: text("macos-shortcuts").flatMap(TerminalRuntime.Config.MacShortcuts.init(rawValue:)) ?? .ask,
            abnormalCommandExitRuntime: .milliseconds(UInt32(bits("abnormal-command-exit-runtime"))),
            scrollbar: text("scrollbar").flatMap(TerminalRuntime.Config.Scrollbar.init(rawValue:)) ?? .system,
            commandPaletteEntries: TerminalRuntime.Command.builtIns,
            progressStyle: flag("progress-style")
        )
    }
}

extension TerminalRuntime {
    /// One immutable native projection of an effective configuration.
    /// No handles, borrowed strings or mutable core storage escape into this value.
    nonisolated struct ConfigSnapshot: Sendable {
        let loaded: Bool
        var errors: [String]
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
        let commandPaletteEntries: [TerminalRuntime.Command]
        let progressStyle: Bool
    }
}

extension TerminalRuntime.ConfigSnapshot {
    @MainActor
    init(handle: TerminalRuntime.ConfigHandle?) {
        if let handle {
            var projected = handle.storage.display
            projected.errors = handle.errors
            self = projected
        } else {
            self = .unloaded()
        }
    }

    nonisolated static func unloaded() -> Self {
        let backgroundColor = Color(NSColor.windowBackgroundColor)
        let background = NSColor(backgroundColor)
        let splitDividerColor = Color(background.darken(by: background.isLightColor ? 0.08 : 0.4))
        return Self(
            loaded: false,
            errors: [],
            window: TerminalRuntime.WindowConfig(positionX: nil, positionY: nil, stepResize: true, focusFollowsMouse: false, maximize: true, titleFontFamily: nil),
            bellFeatures: .defaultValue,
            bellAudioPath: nil,
            bellAudioVolume: 0.5,
            notifyOnCommandFinish: .never,
            notifyOnCommandFinishAction: .bell,
            notifyOnCommandFinishAfter: .milliseconds(5000),
            splitPreserveZoom: .init(),
            inheritance: .init(font: true, window: true, tab: true, split: true),
            initialWindow: true,
            shouldQuitAfterLastWindowClosed: true,
            title: nil,
            windowSaveState: "",
            windowNewTabPosition: "",
            windowDecorations: true,
            windowTheme: nil,
            dragHandle: .auto,
            macosWindowButtons: .visible,
            macosTitlebarStyle: .hidden,
            macosTitlebarProxyIcon: .visible,
            macosDockDropBehavior: .new_tab,
            macosWindowShadow: false,
            macosHidden: .never,
            backgroundColor: backgroundColor,
            backgroundOpacity: 1,
            backgroundBlur: .disabled,
            unfocusedSplitOpacity: 1,
            unfocusedSplitFill: .white,
            splitDividerColor: splitDividerColor,
            quickTerminalPosition: .top,
            quickTerminalScreen: .main,
            quickTerminalAnimationDuration: 0.2,
            quickTerminalAutoHide: true,
            quickTerminalSpaceBehavior: .move,
            quickTerminalSize: QuickTerminalSize(),
            resizeOverlay: .after_first,
            resizeOverlayPosition: .center,
            resizeOverlayDuration: 1000,
            undoTimeout: .milliseconds(5000),
            autoSecureInput: true,
            secureInputIndication: true,
            macosAppleScript: true,
            macosShortcuts: .ask,
            abnormalCommandExitRuntime: .milliseconds(250),
            scrollbar: .system,
            commandPaletteEntries: [],
            progressStyle: true
        )
    }
}
