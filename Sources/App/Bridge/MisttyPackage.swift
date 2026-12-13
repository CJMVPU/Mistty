import os
import SwiftUI

// MARK: Notifications

extension TerminalRuntime {
    // The user notification category identifier
    static let userNotificationCategory = "com.cjmvpu.mistty.userNotification"

    // The user notification "Show" action
    static let userNotificationActionShow = "com.cjmvpu.mistty.userNotification.Show"
}

// MARK: General Helpers

extension TerminalRuntime {
    enum LaunchSource: String {
        case cli
        case app
    }

    /// Returns the mechanism that launched the app. This is based on an env var so
    /// its up to the env var being set in the correct circumstance.
    static var launchSource: LaunchSource {
        guard let envValue = ProcessInfo.processInfo.misttyVariable("MAC_LAUNCH_SOURCE") else {
            // We default to the CLI because the app bundle always sets the
            // source. If its unset we assume we're in a CLI environment.
            return .cli
        }

        // If the env var is set but its unknown then we default back to the app.
        return envValue == "zig_run" ? .cli : LaunchSource(rawValue: envValue) ?? .app
    }
}

extension TerminalRuntime {
    enum SetFloatWindow { case on, off, toggle }
    enum SetSecureInput { case on, off, toggle }

    /// Order matches the goto_split choices in BindingCommandParser.
    enum SplitFocusDirection: Int { case previous, next, up, left, down, right }
    typealias SplitResizeDirection = SplitTree<SurfaceView>.Spatial.Direction
}

// MARK: SplitFocusDirection Extensions

extension TerminalRuntime.SplitFocusDirection {
    /// Convert to a SplitTree.FocusDirection for the given ViewType.
    func toSplitTreeFocusDirection<ViewType>() -> SplitTree<ViewType>.FocusDirection {
        switch self {
        case .previous:
            return .previous

        case .next:
            return .next

        case .up:
            return .spatial(.up)

        case .down:
            return .spatial(.down)

        case .left:
            return .spatial(.left)

        case .right:
            return .spatial(.right)
        }
    }
}

extension TerminalRuntime {
    /// One representation of clipboard contents. The data is binary-safe;
    /// textual consumers use `string`.
    struct ClipboardContent {
        let mime: String
        let data: Data

        /// The data as text, if it is valid UTF-8.
        var string: String? { String(data: data, encoding: .utf8) }
    }

    /// Enum for the macos-window-buttons config option
    nonisolated enum MacOSWindowButtons: String, Sendable {
        case visible
        case hidden
    }

    /// Enum for the macos-titlebar-proxy-icon config option
    enum MacOSTitlebarProxyIcon: String {
        case visible
        case hidden
    }

    /// Enum for auto-update-channel config option

}

// Make the input enum hashable.
