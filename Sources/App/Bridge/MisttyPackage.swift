import os
import SwiftUI

// MARK: C Extensions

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

// MARK: Swift Types for C Types

extension TerminalRuntime {
    enum SetFloatWIndow {
        case on
        case off
        case toggle

        static func from(_ c: ActionFloatWindow) -> Self? {
            switch c {
            case ActionFloatWindow.on:
                return .on

            case ActionFloatWindow.off:
                return .off

            case ActionFloatWindow.toggle:
                return .toggle

            default:
                return nil
            }
        }
    }

    enum SetSecureInput {
        case on
        case off
        case toggle

        static func from(_ c: ActionSecureInput) -> Self? {
            switch c {
            case ActionSecureInput.on:
                return .on

            case ActionSecureInput.off:
                return .off

            case ActionSecureInput.toggle:
                return .toggle

            default:
                return nil
            }
        }
    }

    /// An enum that is used for the directions that a split focus event can change.
    enum SplitFocusDirection {
        case previous, next, up, down, left, right

        /// Initialize from a Ghostty API enum.
        static func from(direction: ActionGotoSplit) -> Self? {
            switch direction {
            case ActionGotoSplit.previous:
                return .previous

            case ActionGotoSplit.next:
                return .next

            case ActionGotoSplit.up:
                return .up

            case ActionGotoSplit.down:
                return .down

            case ActionGotoSplit.left:
                return .left

            case ActionGotoSplit.right:
                return .right

            default:
                return nil
            }
        }
    }

    /// Enum used for resizing splits. This is the direction the split divider will move.
    enum SplitResizeDirection {
        case up, down, left, right

        static func from(direction: ActionResizeSplitDirection) -> Self? {
            switch direction {
            case ActionResizeSplitDirection.up:
                return .up
            case ActionResizeSplitDirection.down:
                return .down
            case ActionResizeSplitDirection.left:
                return .left
            case ActionResizeSplitDirection.right:
                return .right
            default:
                return nil
            }
        }
    }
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
