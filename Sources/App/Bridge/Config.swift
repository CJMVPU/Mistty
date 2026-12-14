import SwiftUI
import Observation

extension TerminalRuntime {
    /// Observable publication of a matched core resource and immutable native snapshot.
    @MainActor @Observable @dynamicMemberLookup class Config {
        /// One assignment publishes a coherent generation; observers cannot see a new
        /// snapshot paired with an old handle. Replacing state releases the old owner.
        private var state: State

        private struct State {
            let handle: ConfigHandle?
            let snapshot: ConfigSnapshot

            init(handle: ConfigHandle?) {
                self.handle = handle
                self.snapshot = ConfigSnapshot(handle: handle)
            }
        }

        /// Borrowed only by the internal bridge while this Config remains alive.
        var config: OptionGeneration? { state.handle?.value }
        var snapshot: ConfigSnapshot { state.snapshot }

        subscript<Value>(dynamicMember keyPath: KeyPath<ConfigSnapshot, Value>) -> Value {
            snapshot[keyPath: keyPath]
        }

        init(handle: ConfigHandle?) {
            state = State(handle: handle)
        }

        convenience init(at path: String? = nil, finalize: Bool = true) {
            self.init(handle: ConfigHandle.load(at: path, finalize: finalize))
        }

        private init(state: State) { self.state = state }

        /// Capture the generation before dispatch. A callback may reload its source wrapper.
        func frozen() -> Config { Config(state: state) }

        func applyingAppearance(dark: Bool) -> Config {
            guard let handle = state.handle?.replayIfNeeded(dark: dark) else { return self }
            return Config(handle: handle)
        }

        func replace(with handle: ConfigHandle) {
            state = State(handle: handle)
        }

        /// Synchronous core callbacks can replace this Config or its generation.
        /// Keep the exact handle alive through success or failure.
        func withGeneration<Result>(_ body: (OptionGeneration) throws -> Result) rethrows -> Result? {
            guard let handle = state.handle else { return nil }
            return try withExtendedLifetime(handle) { try body(handle.value) }
        }

        /// Project a single generation even across reentrant session creation.
        func withSessionSource<Result>(_ body: (PaneStyleUpdate, SessionDefaults, String?, FontGridPlan) throws -> Result) rethrows -> Result? {
            guard let handle = state.handle else { return nil }
            guard let plan = handle.storage.allocation.fontPlan, let style = handle.paneStyle else { return nil }
            return try withExtendedLifetime(handle) { try body(style, handle.storage.allocation.session, handle.storage.display.title, plan) }
        }

        // MARK: - Keybindings

        /// Return the key equivalent for the given action. The action is the name of the action
        /// in the Mistty configuration. For example `keybind = cmd+q=quit` in Mistty
        /// configuration would be "quit" action.
        ///
        /// Returns nil if there is no key equivalent for the given action.
        @MainActor func keyboardShortcut(for action: String) -> KeyboardShortcut? {
            guard let trigger = keybindTrigger(for: action) else { return nil }
            return TerminalRuntime.keyboardShortcut(for: trigger)
        }

        var selectionPolicy: SessionSelectionPolicy { state.handle?.storage.selectionPolicy ?? .init() }
        var keyBindings: ConfigurationKeyBindings? { state.handle?.keyBindings }

        func keybindTrigger(for action: String) -> KeyTrigger? {
            state.handle?.keybindTrigger(for: action)
        }

        // Snapshot properties are forwarded via @dynamicMemberLookup on `ConfigSnapshot`.
    }
}

// MARK: Configuration Enums

extension TerminalRuntime.Config {

    typealias BackgroundBlur = WindowBackgroundBlur

    nonisolated struct BellFeatures: OptionSet, Sendable {
        let rawValue: CUnsignedInt

        static let system = BellFeatures(rawValue: 1 << 0)
        static let audio = BellFeatures(rawValue: 1 << 1)
        static let attention = BellFeatures(rawValue: 1 << 2)
        static let title = BellFeatures(rawValue: 1 << 3)
        static let border = BellFeatures(rawValue: 1 << 4)

        static let defaultValue = BellFeatures([.attention, .title])
    }

    nonisolated struct SplitPreserveZoom: OptionSet, Sendable {
        let rawValue: CUnsignedInt

        static let navigation = SplitPreserveZoom(rawValue: 1 << 0)
    }

    nonisolated enum MacDockDropBehavior: String, Sendable {
        case new_tab = "new-tab"
        case new_window = "new-window"
    }

    nonisolated enum MacHidden: String, Sendable {
        case never
        case always
    }

    nonisolated enum MacShortcuts: String, Sendable {
        case allow
        case deny
        case ask
    }

    nonisolated enum Scrollbar: String, Sendable {
        case system
        case never
    }

    nonisolated enum ResizeOverlay: String, Sendable {
        case always
        case never
        case after_first = "after-first"
    }

    nonisolated enum ResizeOverlayPosition: String, Sendable {
        case center
        case top_left = "top-left"
        case top_center = "top-center"
        case top_right = "top-right"
        case bottom_left = "bottom-left"
        case bottom_center = "bottom-center"
        case bottom_right = "bottom-right"

        func top() -> Bool {
            switch self {
            case .top_left, .top_center, .top_right: return true
            default: return false
            }
        }

        func bottom() -> Bool {
            switch self {
            case .bottom_left, .bottom_center, .bottom_right: return true
            default: return false
            }
        }

        func left() -> Bool {
            switch self {
            case .top_left, .bottom_left: return true
            default: return false
            }
        }

        func right() -> Bool {
            switch self {
            case .top_right, .bottom_right: return true
            default: return false
            }
        }
    }

    nonisolated enum NotifyOnCommandFinish: String, Sendable {
        case never
        case unfocused
        case always
    }

    nonisolated struct NotifyOnCommandFinishAction: OptionSet, Sendable {
        let rawValue: CUnsignedInt

        static let bell = NotifyOnCommandFinishAction(rawValue: 1 << 0)
        static let notify = NotifyOnCommandFinishAction(rawValue: 1 << 1)
    }

    nonisolated enum MacOSTitlebarStyle: String, Sendable {
        static let `default` = MacOSTitlebarStyle.transparent
        case native, transparent, tabs, hidden
    }

    nonisolated enum DragHandle: String, Sendable {
        case always, auto, never
    }
}
