import AppIntents
import Cocoa
import SwiftUI

extension TerminalRuntime {
    struct Input {
        typealias Key = PhysicalKey
    }

    // MARK: Keyboard Shortcuts

    /// Return the key equivalent for the given trigger.
    ///
    /// Returns nil if the trigger doesn't have an equivalent KeyboardShortcut. This is possible
    /// because Ghostty input triggers are a superset of what can be represented by a macOS
    /// KeyboardShortcut. For example, macOS doesn't have any way to represent function keys
    /// (F1, F2, ...) with a KeyboardShortcut. This doesn't represent a practical issue because input
    /// handling for Ghostty is handled at a lower level (usually). This function should generally only
    /// be used for things like NSMenu that only support keyboard shortcuts anyways.
    @MainActor static func keyboardShortcut(for trigger: KeyTrigger) -> KeyboardShortcut? {
        let modifierFlags = Self.eventModifierFlags(mods: trigger.mods)
        let key: KeyEquivalent
        switch trigger.tag {
        case InputTriggerTag.physical:
            let physical = trigger.key.physical
            if let equivalent = Self.keyToEquivalent[physical] {
                key = equivalent
            } else {
                guard
                    Self.writingSystemKeyRange.contains(physical.rawValue),
                    let inputKey = Input.Key(cKey: physical),
                    let keyCode = inputKey.keyCode,
                    // Command can select a distinct layout table. Other modifiers remain
                    // separate in the menu's modifier mask and must not affect this character.
                    let character = KeyboardLayout.character(
                        for: keyCode,
                        modifiers: modifierFlags.intersection(.command))
                else { return nil }

                // Printable physical keys must be translated through the current layout.
                key = KeyEquivalent(character)
            }

        case InputTriggerTag.unicode:
            guard
                let scalar = UnicodeScalar(trigger.key.code),
                let normalized = Character(scalar).lowercased().first
            else { return nil }
            key = KeyEquivalent(normalized)

        case InputTriggerTag.catchAll:
            // catch_all matches any key, so it can't be represented as a KeyboardShortcut
            return nil

        default:
            return nil
        }

        return KeyboardShortcut(
            key,
            modifiers: EventModifiers(nsFlags: modifierFlags))
    }

    // MARK: Mods

    /// Returns the event modifier flags set for the Ghostty mods enum.
    nonisolated static func eventModifierFlags(mods: KeyModifiers) -> NSEvent.ModifierFlags {
        var flags = NSEvent.ModifierFlags(rawValue: 0)
        if mods.rawValue & KeyModifiers.shift.rawValue != 0 { flags.insert(.shift) }
        if mods.rawValue & KeyModifiers.ctrl.rawValue != 0 { flags.insert(.control) }
        if mods.rawValue & KeyModifiers.alt.rawValue != 0 { flags.insert(.option) }
        if mods.rawValue & KeyModifiers.super.rawValue != 0 { flags.insert(.command) }
        return flags
    }

    /// Translate event modifier flags to a mistty mods enum.
    nonisolated static func misttyMods(_ flags: NSEvent.ModifierFlags) -> KeyModifiers {
        var mods: UInt32 = KeyModifiers.none.rawValue

        if flags.contains(.shift) { mods |= KeyModifiers.shift.rawValue }
        if flags.contains(.control) { mods |= KeyModifiers.ctrl.rawValue }
        if flags.contains(.option) { mods |= KeyModifiers.alt.rawValue }
        if flags.contains(.command) { mods |= KeyModifiers.super.rawValue }
        if flags.contains(.capsLock) { mods |= KeyModifiers.caps.rawValue }

        // Handle sided input. We can't tell that both are pressed in the
        // Ghostty structure but that's okay -- we don't use that information.
        let rawFlags = flags.rawValue
        if rawFlags & UInt(NX_DEVICERSHIFTKEYMASK) != 0 { mods |= KeyModifiers.shiftRight.rawValue }
        if rawFlags & UInt(NX_DEVICERCTLKEYMASK) != 0 { mods |= KeyModifiers.ctrlRight.rawValue }
        if rawFlags & UInt(NX_DEVICERALTKEYMASK) != 0 { mods |= KeyModifiers.altRight.rawValue }
        if rawFlags & UInt(NX_DEVICERCMDKEYMASK) != 0 { mods |= KeyModifiers.superRight.rawValue }

        return KeyModifiers(mods)
    }

    /// A map from the Ghostty key enum to the keyEquivalent string for shortcuts. Note that
    /// not all mistty key enum values are represented here because not all of them can be
    /// mapped to a KeyEquivalent.
    static let keyToEquivalent: [PhysicalKeyCode: KeyEquivalent] = [
        // Function keys
        PhysicalKeyCode.arrowUp: .upArrow,
        PhysicalKeyCode.arrowDown: .downArrow,
        PhysicalKeyCode.arrowLeft: .leftArrow,
        PhysicalKeyCode.arrowRight: .rightArrow,
        PhysicalKeyCode.home: .home,
        PhysicalKeyCode.end: .end,
        PhysicalKeyCode.delete: .deleteForward,
        PhysicalKeyCode.pageUp: .pageUp,
        PhysicalKeyCode.pageDown: .pageDown,
        PhysicalKeyCode.escape: .escape,
        PhysicalKeyCode.enter: .return,
        PhysicalKeyCode.tab: .tab,
        PhysicalKeyCode.backspace: .delete,
        PhysicalKeyCode.space: .space,
    ]

    /// The contiguous W3C "Writing System Keys" § 3.1.1 key range.
    private static let writingSystemKeyRange =
        PhysicalKeyCode.backquote.rawValue...PhysicalKeyCode.slash.rawValue
}

// MARK: TerminalRuntime.Input.BindingFlags

extension TerminalRuntime.Input {
    /// `BindingOptions`
    nonisolated struct BindingFlags: OptionSet, Sendable {
        let rawValue: UInt32

        static let consumed = BindingFlags(rawValue: BindingOptions.consumed.rawValue)
        static let all = BindingFlags(rawValue: BindingOptions.all.rawValue)
        static let global = BindingFlags(rawValue: BindingOptions.global.rawValue)
        static let performable = BindingFlags(rawValue: BindingOptions.performable.rawValue)

        init(rawValue: UInt32) {
            self.rawValue = rawValue
        }

        init(cFlags: BindingOptions) {
            self.rawValue = cFlags.rawValue
        }

        var cFlags: BindingOptions {
            BindingOptions(rawValue)
        }
    }
}

// MARK: TerminalRuntime.Input.KeyEvent

extension TerminalRuntime.Input {
    /// `InputKey`
    struct KeyEvent {
        let action: Action
        let key: Key?
        let keyCode: UInt32
        var text: String?
        var composing: Bool
        let mods: Mods
        let consumedMods: Mods
        let unshiftedCodepoint: UInt32

        init(
            key: Key,
            action: Action = .press,
            text: String? = nil,
            composing: Bool = false,
            mods: Mods = [],
            consumedMods: Mods = [],
            unshiftedCodepoint: UInt32 = 0
        ) {
            self.key = key
            self.keyCode = UInt32(key.keyCode ?? 0)
            self.action = action
            self.text = text
            self.composing = composing
            self.mods = mods
            self.consumedMods = consumedMods
            self.unshiftedCodepoint = unshiftedCodepoint
        }

        /// Preserve unknown hardware codes and IME's synthetic code zero.
        init(keyCode: UInt32, action: Action, text: String? = nil, composing: Bool = false,
             mods: Mods = [], consumedMods: Mods = [], unshiftedCodepoint: UInt32 = 0) {
            self.keyCode = keyCode
            self.key = UInt16(exactly: keyCode).flatMap(Key.init(keyCode:))
            self.action = action
            self.text = text
            self.composing = composing
            self.mods = mods
            self.consumedMods = consumedMods
            self.unshiftedCodepoint = unshiftedCodepoint
        }

        /// Executes a closure with a temporary C representation of this KeyEvent.
        ///
        /// This method safely converts the Swift KeyEntity to a C `InputKey` struct
        /// and passes it to the provided closure. The C struct is only valid within the closure's
        /// execution scope. The text field's C string pointer is managed automatically and will
        /// be invalid after the closure returns.
        ///
        /// - Parameter execute: A closure that receives the C struct and returns a value
        /// - Returns: The value returned by the closure
        @discardableResult
        func withCValue<T>(execute: (InputKey) -> T) -> T {
            var keyEvent = InputKey()
            keyEvent.action = action.cAction
            // IME and scripted keys without a native code historically synthesize code zero (A).
            let physicalKey = keyCode == 0 ? Key.a : key?.terminalBindingKey
            keyEvent.physical_key = physicalKey?.cKey ?? PhysicalKeyCode.unidentified
            keyEvent.composing = composing
            keyEvent.mods = mods.cMods
            keyEvent.consumed_mods = consumedMods.cMods
            keyEvent.unshifted_codepoint = unshiftedCodepoint

            // Handle text with proper memory management
            if let text = text {
                return text.withCString { textPtr in
                    keyEvent.text = textPtr
                    return execute(keyEvent)
                }
            } else {
                keyEvent.text = nil
                return execute(keyEvent)
            }
        }
    }
}

extension TerminalRuntime.Input.KeyEvent {
    /// Create a translated key event for programmatic input (e.g. AppleScript).
    ///
    /// - Parameters:
    ///   - key: The key being pressed or released.
    ///   - action: The key action.
    ///   - mods: The full set of modifiers for the event.
    ///   - translationMods: The subset of `mods` that participates in text
    ///     translation. Use `Surface.keyTranslationMods(_:)` so that
    ///     configuration such as `macos-option-as-alt` is honored.
    ///
    /// - Note: Translation is a single stateless pass through the keyboard layout.
    ///   A key that starts a dead-key sequence (e.g. option+E on a US layout)
    ///   produces its standalone character or nothing.
    @MainActor
    init(
        synthesizing key: TerminalRuntime.Input.Key,
        action: TerminalRuntime.Input.Action,
        mods: TerminalRuntime.Input.Mods,
        translationMods: TerminalRuntime.Input.Mods
    ) {
        let keyCode = key.keyCode

        // Control never contributes to the translation of text,
        // matching `NSEvent.misttyCharacters`.
        let text: String?
        if action == .release {
            // We don't need to attach text to a release key event,
            // as real NSEvents don't carry them in most cases.
            text = nil
        } else {
            text = keyCode
                .flatMap {
                    KeyboardLayout.character(
                        for: $0,
                        modifiers: translationMods.nsFlags.subtracting(.control))
                }
                .flatMap { String($0).keyEventText }
        }

        // The unshifted codepoint ignores all modifiers. Control characters are
        // reported as no codepoint (0) so that Ghostty encodes such keys from
        // the key enum instead.
        let unshiftedCodepoint = keyCode
            .flatMap { KeyboardLayout.character(for: $0, modifiers: []) }
            .flatMap { String($0).keyEventText }?
            .unicodeScalars.first?.value ?? 0

        self.init(
            key: key,
            action: action,
            text: text,
            mods: mods,
            // Same as `NSEvent.terminalKeyEvent`
            consumedMods: translationMods.subtracting([.ctrl, .super]),
            unshiftedCodepoint: unshiftedCodepoint
        )
    }
}

// MARK: TerminalRuntime.Input.Action

extension TerminalRuntime.Input {
    /// `InputAction`
    nonisolated enum Action: String, CaseIterable {
        case release
        case press
        case `repeat`

        var cAction: InputAction {
            switch self {
            case .release: InputAction.release
            case .press: InputAction.press
            case .repeat: InputAction.repeat
            }
        }
    }
}

nonisolated extension TerminalRuntime.Input.Action: AppEnum {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Key Action")

    static let caseDisplayRepresentations: [TerminalRuntime.Input.Action: DisplayRepresentation] = [
        .release: "Release",
        .press: "Press",
        .repeat: "Repeat"
    ]
}

// MARK: TerminalRuntime.Input.MouseEvent

extension TerminalRuntime.Input {
    /// Represents a mouse input event with button state, button type, and modifier keys.
    struct MouseButtonEvent {
        let action: MouseState
        let button: MouseButton
        let mods: Mods

        init(
            action: MouseState,
            button: MouseButton,
            mods: Mods = []
        ) {
            self.action = action
            self.button = button
            self.mods = mods
        }

        /// Creates a MouseEvent from C enum values.
        ///
        /// This initializer converts C-style mouse input enums to Swift types.
        /// Returns nil if any of the C enum values are invalid or unsupported.
        ///
        /// - Parameters:
        ///   - state: The mouse button state (press/release)
        ///   - button: The mouse button that was pressed/released
        ///   - mods: The modifier keys held during the mouse event
        init?(state: InputMouseState, button: InputMouseButton, mods: KeyModifiers) {
            // Convert state
            switch state {
            case InputMouseState.release: self.action = .release
            case InputMouseState.press: self.action = .press
            default: return nil
            }

            // Convert button
            switch button {
            case InputMouseButton.unknown: self.button = .unknown
            case InputMouseButton.left: self.button = .left
            case InputMouseButton.right: self.button = .right
            case InputMouseButton.middle: self.button = .middle
            default: return nil
            }

            // Convert modifiers
            self.mods = Mods(cMods: mods)
        }
    }

    /// Represents a mouse position/movement event with coordinates and modifier keys.
    struct MousePosEvent {
        let x: Double
        let y: Double
        let mods: Mods

        init(
            x: Double,
            y: Double,
            mods: Mods = []
        ) {
            self.x = x
            self.y = y
            self.mods = mods
        }
    }

    /// Represents a mouse scroll event with scroll deltas and modifier keys.
    struct MouseScrollEvent {
        let x: Double
        let y: Double
        let mods: ScrollMods

        init(
            x: Double,
            y: Double,
            mods: ScrollMods = .init()
        ) {
            self.x = x
            self.y = y
            self.mods = mods
        }
    }
}

// MARK: TerminalRuntime.Input.MouseState

extension TerminalRuntime.Input {
    /// `InputMouseState`
    nonisolated enum MouseState: String, CaseIterable {
        case release
        case press

        var cMouseState: InputMouseState {
            switch self {
            case .release: InputMouseState.release
            case .press: InputMouseState.press
            }
        }
    }
}

nonisolated extension TerminalRuntime.Input.MouseState: AppEnum {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Mouse State")

    static let caseDisplayRepresentations: [TerminalRuntime.Input.MouseState: DisplayRepresentation] = [
        .release: "Release",
        .press: "Press"
    ]
}

// MARK: TerminalRuntime.Input.MouseButton

extension TerminalRuntime.Input {
    /// `InputMouseButton`
    nonisolated enum MouseButton: String, CaseIterable {
        case unknown
        case left
        case right
        case middle
        case four
        case five
        case six
        case seven
        case eight
        case nine
        case ten
        case eleven

        var cMouseButton: InputMouseButton {
            switch self {
            case .unknown: InputMouseButton.unknown
            case .left: InputMouseButton.left
            case .right: InputMouseButton.right
            case .middle: InputMouseButton.middle
            case .four: InputMouseButton.four
            case .five: InputMouseButton.five
            case .six: InputMouseButton.six
            case .seven: InputMouseButton.seven
            case .eight: InputMouseButton.eight
            case .nine: InputMouseButton.nine
            case .ten: InputMouseButton.ten
            case .eleven: InputMouseButton.eleven
            }
        }

        /// Initialize from NSEvent.buttonNumber
        /// NSEvent buttonNumber: 0=left, 1=right, 2=middle, 3=back (button 8), 4=forward (button 9), etc.
        init(fromNSEventButtonNumber buttonNumber: Int) {
            switch buttonNumber {
            case 0: self = .left
            case 1: self = .right
            case 2: self = .middle
            case 3: self = .eight   // Back button
            case 4: self = .nine    // Forward button
            case 5: self = .six
            case 6: self = .seven
            case 7: self = .four
            case 8: self = .five
            case 9: self = .ten
            case 10: self = .eleven
            default: self = .unknown
            }
        }
    }
}

nonisolated extension TerminalRuntime.Input.MouseButton: AppEnum {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Mouse Button")

    static let caseDisplayRepresentations: [TerminalRuntime.Input.MouseButton: DisplayRepresentation] = [
        .unknown: "Unknown",
        .left: "Left",
        .right: "Right",
        .middle: "Middle"
    ]

    static let allCases: [TerminalRuntime.Input.MouseButton] = [
        .left,
        .right,
        .middle,
    ]
}

// MARK: TerminalRuntime.Input.ScrollMods

extension TerminalRuntime.Input {
    struct ScrollMods {
        var precision = false
        var momentum: Momentum = .none
    }
}

// MARK: TerminalRuntime.Input.Momentum

extension TerminalRuntime.Input {
    /// Momentum phase for scroll events.
    nonisolated enum Momentum: UInt8, CaseIterable {
        case none = 0
        case began = 1
        case stationary = 2
        case changed = 3
        case ended = 4
        case cancelled = 5
        case mayBegin = 6
    }
}

nonisolated extension TerminalRuntime.Input.Momentum: AppEnum {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Scroll Momentum")

    static let caseDisplayRepresentations: [TerminalRuntime.Input.Momentum: DisplayRepresentation] = [
        .none: "None",
        .began: "Began",
        .stationary: "Stationary",
        .changed: "Changed",
        .ended: "Ended",
        .cancelled: "Cancelled",
        .mayBegin: "May Begin"
    ]
}

import AppKit

extension TerminalRuntime.Input.Momentum {
    /// Create a Momentum from an NSEvent.Phase
    init(_ phase: NSEvent.Phase) {
        switch phase {
        case .began: self = .began
        case .stationary: self = .stationary
        case .changed: self = .changed
        case .ended: self = .ended
        case .cancelled: self = .cancelled
        case .mayBegin: self = .mayBegin
        default: self = .none
        }
    }
}

// MARK: TerminalRuntime.Input.Mods

extension TerminalRuntime.Input {
    /// `KeyModifiers`
    nonisolated struct Mods: OptionSet {
        let rawValue: UInt32

        static let none = Mods(rawValue: KeyModifiers.none.rawValue)
        static let shift = Mods(rawValue: KeyModifiers.shift.rawValue)
        static let ctrl = Mods(rawValue: KeyModifiers.ctrl.rawValue)
        static let alt = Mods(rawValue: KeyModifiers.alt.rawValue)
        static let `super` = Mods(rawValue: KeyModifiers.super.rawValue)
        static let caps = Mods(rawValue: KeyModifiers.caps.rawValue)
        static let shiftRight = Mods(rawValue: KeyModifiers.shiftRight.rawValue)
        static let ctrlRight = Mods(rawValue: KeyModifiers.ctrlRight.rawValue)
        static let altRight = Mods(rawValue: KeyModifiers.altRight.rawValue)
        static let superRight = Mods(rawValue: KeyModifiers.superRight.rawValue)

        var cMods: KeyModifiers {
            KeyModifiers(rawValue)
        }

        init(rawValue: UInt32) {
            self.rawValue = rawValue
        }

        init(cMods: KeyModifiers) {
            self.rawValue = cMods.rawValue
        }

        init(nsFlags: NSEvent.ModifierFlags) {
            self.init(cMods: TerminalRuntime.misttyMods(nsFlags))
        }

        var nsFlags: NSEvent.ModifierFlags {
            TerminalRuntime.eventModifierFlags(mods: cMods)
        }
    }
}

// MARK: TerminalRuntime.Input.Key

nonisolated extension TerminalRuntime.Input.Key {
    init?(cKey: PhysicalKeyCode) {
        // App Intents expose only their existing subset of physical keys.
        guard let key = Self(protocolID: cKey.rawValue), Self.allCases.contains(key) else { return nil }
        self = key
    }

    var cKey: PhysicalKeyCode { PhysicalKeyCode(rawValue: protocolID) }

}

nonisolated extension TerminalRuntime.Input.Key: AppEnum {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Key")

    // Only include keys that have Mac keycodes for App Intents
    static var allCases: [TerminalRuntime.Input.Key] {
        return [
            // Letters (A-Z)
            .a, .b, .c, .d, .e, .f, .g, .h, .i, .j, .k, .l, .m, .n, .o, .p, .q, .r, .s, .t, .u, .v, .w, .x, .y, .z,

            // Numbers (0-9)
            .digit0, .digit1, .digit2, .digit3, .digit4, .digit5, .digit6, .digit7, .digit8, .digit9,

            // Common Control Keys
            .space, .enter, .tab, .backspace, .escape, .delete,

            // Arrow Keys
            .arrowUp, .arrowDown, .arrowLeft, .arrowRight,

            // Navigation Keys
            .home, .end, .pageUp, .pageDown, .insert,

            // Function Keys (F1-F20)
            .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12,
            .f13, .f14, .f15, .f16, .f17, .f18, .f19, .f20,

            // Modifier Keys
            .shiftLeft, .shiftRight, .controlLeft, .controlRight, .altLeft, .altRight,
            .metaLeft, .metaRight, .capsLock,

            // Punctuation & Symbols
            .minus, .equal, .backquote, .bracketLeft, .bracketRight, .backslash,
            .semicolon, .quote, .comma, .period, .slash,

            // Numpad
            .numLock, .numpad0, .numpad1, .numpad2, .numpad3, .numpad4, .numpad5,
            .numpad6, .numpad7, .numpad8, .numpad9, .numpadAdd, .numpadSubtract,
            .numpadMultiply, .numpadDivide, .numpadDecimal, .numpadEqual,
            .numpadEnter, .numpadComma,

            // Media Keys
            .audioVolumeUp, .audioVolumeDown, .audioVolumeMute,

            // International Keys
            .intlBackslash, .intlRo, .intlYen,

            // Other
            .contextMenu
        ]
    }

    static let caseDisplayRepresentations: [TerminalRuntime.Input.Key: DisplayRepresentation] = [
        // Letters (A-Z)
        .a: "A", .b: "B", .c: "C", .d: "D", .e: "E", .f: "F", .g: "G", .h: "H", .i: "I", .j: "J",
        .k: "K", .l: "L", .m: "M", .n: "N", .o: "O", .p: "P", .q: "Q", .r: "R", .s: "S", .t: "T",
        .u: "U", .v: "V", .w: "W", .x: "X", .y: "Y", .z: "Z",

        // Numbers (0-9)
        .digit0: "0", .digit1: "1", .digit2: "2", .digit3: "3", .digit4: "4",
        .digit5: "5", .digit6: "6", .digit7: "7", .digit8: "8", .digit9: "9",

        // Common Control Keys
        .space: "Space",
        .enter: "Enter",
        .tab: "Tab",
        .backspace: "Backspace",
        .escape: "Escape",
        .delete: "Delete",

        // Arrow Keys
        .arrowUp: "Up Arrow",
        .arrowDown: "Down Arrow",
        .arrowLeft: "Left Arrow",
        .arrowRight: "Right Arrow",

        // Navigation Keys
        .home: "Home",
        .end: "End",
        .pageUp: "Page Up",
        .pageDown: "Page Down",
        .insert: "Insert",

        // Function Keys (F1-F20)
        .f1: "F1", .f2: "F2", .f3: "F3", .f4: "F4", .f5: "F5", .f6: "F6",
        .f7: "F7", .f8: "F8", .f9: "F9", .f10: "F10", .f11: "F11", .f12: "F12",
        .f13: "F13", .f14: "F14", .f15: "F15", .f16: "F16", .f17: "F17",
        .f18: "F18", .f19: "F19", .f20: "F20",

        // Modifier Keys
        .shiftLeft: "Left Shift",
        .shiftRight: "Right Shift",
        .controlLeft: "Left Control",
        .controlRight: "Right Control",
        .altLeft: "Left Alt",
        .altRight: "Right Alt",
        .metaLeft: "Left Command",
        .metaRight: "Right Command",
        .capsLock: "Caps Lock",

        // Punctuation & Symbols
        .minus: "Minus (-)",
        .equal: "Equal (=)",
        .backquote: "Backtick (`)",
        .bracketLeft: "Left Bracket ([)",
        .bracketRight: "Right Bracket (])",
        .backslash: "Backslash (\\)",
        .semicolon: "Semicolon (;)",
        .quote: "Quote (')",
        .comma: "Comma (,)",
        .period: "Period (.)",
        .slash: "Slash (/)",

        // Numpad
        .numLock: "Num Lock",
        .numpad0: "Numpad 0", .numpad1: "Numpad 1", .numpad2: "Numpad 2",
        .numpad3: "Numpad 3", .numpad4: "Numpad 4", .numpad5: "Numpad 5",
        .numpad6: "Numpad 6", .numpad7: "Numpad 7", .numpad8: "Numpad 8", .numpad9: "Numpad 9",
        .numpadAdd: "Numpad Add (+)",
        .numpadSubtract: "Numpad Subtract (-)",
        .numpadMultiply: "Numpad Multiply (×)",
        .numpadDivide: "Numpad Divide (÷)",
        .numpadDecimal: "Numpad Decimal",
        .numpadEqual: "Numpad Equal",
        .numpadEnter: "Numpad Enter",
        .numpadComma: "Numpad Comma",

        // Media Keys
        .audioVolumeUp: "Volume Up",
        .audioVolumeDown: "Volume Down",
        .audioVolumeMute: "Volume Mute",

        // International Keys
        .intlBackslash: "International Backslash",
        .intlRo: "International Ro",
        .intlYen: "International Yen",

        // Other
        .contextMenu: "Context Menu"
    ]
}

extension TerminalRuntime.Input {
    /// Classifies one native modifier transition; composing keeps ownership in the IME.
    nonisolated static func modifierAction(
        keyCode: UInt16,
        flags: NSEvent.ModifierFlags,
        composing: Bool
    ) -> Action? {
        let mod: UInt32
        switch keyCode {
        case 0x39: mod = TerminalRuntime.Input.Mods.caps.rawValue
        case 0x38, 0x3C: mod = TerminalRuntime.Input.Mods.shift.rawValue
        case 0x3B, 0x3E: mod = TerminalRuntime.Input.Mods.ctrl.rawValue
        case 0x3A, 0x3D: mod = TerminalRuntime.Input.Mods.alt.rawValue
        case 0x37, 0x36: mod = TerminalRuntime.Input.Mods.super.rawValue
        default: return nil
        }

        // If we're in the middle of a preedit, don't do anything with mods.
        if composing { return nil }

        let mods = TerminalRuntime.Input.Mods(nsFlags: flags)

        // If the key that pressed this is active, its a press, else release.
        var action: TerminalRuntime.Input.Action = .release
        if mods.rawValue & mod != 0 {
            // If the key is pressed, its slightly more complicated, because we
            // want to check if the pressed modifier is the correct side. If the
            // correct side is pressed then its a press event otherwise its a release
            // event with the opposite modifier still held.
            let sidePressed: Bool
            switch keyCode {
            case 0x38:
                sidePressed = flags.rawValue & UInt(NX_DEVICELSHIFTKEYMASK) != 0
            case 0x3C:
                sidePressed = flags.rawValue & UInt(NX_DEVICERSHIFTKEYMASK) != 0
            case 0x3B:
                sidePressed = flags.rawValue & UInt(NX_DEVICELCTLKEYMASK) != 0
            case 0x3E:
                sidePressed = flags.rawValue & UInt(NX_DEVICERCTLKEYMASK) != 0
            case 0x3A:
                sidePressed = flags.rawValue & UInt(NX_DEVICELALTKEYMASK) != 0
            case 0x3D:
                sidePressed = flags.rawValue & UInt(NX_DEVICERALTKEYMASK) != 0
            case 0x37:
                sidePressed = flags.rawValue & UInt(NX_DEVICELCMDKEYMASK) != 0
            case 0x36:
                sidePressed = flags.rawValue & UInt(NX_DEVICERCMDKEYMASK) != 0
            default:
                sidePressed = true
            }

            if sidePressed {
                action = .press
            }
        }

        return action
    }
}
