import Cocoa

extension NSEvent {
    /// Native event value; string lifetime is managed only when the bridge calls C.
    func terminalKeyEvent(
        _ action: TerminalRuntime.Input.Action,
        translationMods: NSEvent.ModifierFlags? = nil,
        text: String? = nil,
        composing: Bool = false
    ) -> TerminalRuntime.Input.KeyEvent {
        // AppKit's composed text is attached by the caller after IME handling.
        // Control and Command never participate in text translation.
        let consumed = (translationMods ?? modifierFlags).subtracting([.control, .command])
        let unshifted: UInt32
        if type == .keyDown || type == .keyUp {
            unshifted = characters(byApplyingModifiers: [])?.unicodeScalars.first?.value ?? 0
        } else {
            unshifted = 0
        }
        return .init(keyCode: UInt32(keyCode), action: action, text: text, composing: composing,
                     mods: .init(nsFlags: modifierFlags), consumedMods: .init(nsFlags: consumed),
                     unshiftedCodepoint: unshifted)
    }

    /// Returns the text to set for a key event for TerminalRuntime.
    ///
    /// This namely contains logic to avoid control characters, since we handle control character
    /// mapping manually within TerminalRuntime.
    var misttyCharacters: String? {
        // If we have no characters associated with this event we do nothing.
        guard let characters else { return nil }

        if characters.count == 1,
           let scalar = characters.unicodeScalars.first {
            // If we have a single control character, then we return the characters
            // without control pressed. We do this because we handle control character
            // encoding directly within Ghostty's KeyEncoder.
            if scalar.value < 0x20 {
                return self.characters(byApplyingModifiers: modifierFlags.subtracting(.control))
            }

            // If we have a single value in the PUA, then it's a function key and
            // we don't want to send PUA ranges down to TerminalRuntime.
            if scalar.value >= 0xF700 && scalar.value <= 0xF8FF {
                return nil
            }
        }

        return characters
    }
}
