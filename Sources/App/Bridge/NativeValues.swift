import AppKit

extension NSPasteboard {
    // Terminal tests can span several event-loop turns while a real PTY is running.
    // Keep their reads and writes on the same private board throughout the request.
    #if MISTTY_TESTING
    @MainActor static var terminalTestBoard: NSPasteboard?
    #endif

    @MainActor static var terminalClipboard: NSPasteboard {
        #if MISTTY_TESTING
        if let terminalTestBoard { return terminalTestBoard }
        #endif
        return .general
    }

    /// The pasteboard for the requested clipboard. Returns nil for locations
    /// macOS can't serve; callers report those as unsupported.
    @MainActor static func mistty(_ clipboard: Clipboard) -> NSPasteboard? {
        switch clipboard {
        case Clipboard.standard:
            return Self.terminalClipboard

        case Clipboard.selection:
            return Self.misttySelection

        case Clipboard.primary:
            // macOS has no primary selection.
            return nil

        default:
            return nil
        }
    }
}

// MARK: Terminal types
nonisolated extension NSColor {
    /// Convert a configuration color to an AppKit color.
    convenience init(mistty: ConfigColor) {
        let red = Double(mistty.r) / 255
        let green = Double(mistty.g) / 255
        let blue = Double(mistty.b) / 255
        self.init(red: red, green: green, blue: blue, alpha: 1)
    }
}
