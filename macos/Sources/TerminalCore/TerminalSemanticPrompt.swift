// OSC 133 changes the cursor's content classification and the row's prompt marker.
// A fresh line may scroll or reallocate the page, so consult the current row afterwards.
nonisolated enum TerminalPromptRow: UInt64 {
    case none, prompt, continuation

    func set(_ row: UnsafeMutablePointer<UInt64>) {
        row.pointee = (row.pointee & ~(3 << 37)) | (rawValue << 37)
    }
}

nonisolated extension PromptCursor {
    func setContent(_ action: TerminalPromptAction, kind: UInt8) {
        switch action {
        case .newPrompt, .newCommand, .promptStart:
            seen!.pointee = true
            semantic!.pointee = 2
            (kind < 2 ? TerminalPromptRow.prompt : .continuation).set(row!.pointee!)
        case .input, .inputUntilEOL:
            semantic!.pointee = 1
        case .output, .endCommand:
            semantic!.pointee = 0
            // Some shells start output at column zero on an inferred continuation.
            if action == .output && column!.pointee == 0 { TerminalPromptRow.none.set(row!.pointee!) }
        case .freshLine:
            return
        }
        clear_at_eol!.pointee = action == .inputUntilEOL
    }

    func apply(_ action: TerminalPromptAction, kind: UInt8, left: UInt16, freshLine: () -> Bool) -> UInt8 {
        let newPrompt = action == .newPrompt || action == .newCommand
        if newPrompt || action == .freshLine {
            let position = column!.pointee
            if position != (position < left ? 0 : left), !freshLine() { return 2 }
        }
        setContent(action, kind: kind)
        return newPrompt ? 1 : 0
    }
}

nonisolated extension TerminalGrid {
    func prompt(_ command: TerminalPromptAction, options: UnsafeBufferPointer<UInt8>, freshLine: () -> Bool) -> Bool {
        let screen = activeStorage
        let kind = UInt8(TerminalPromptOption.kind.read(options)?.tag ?? 0)
        let result = screen.prompt.apply(command, kind: kind, left: geometry.pointee.scrolling_region.left, freshLine: freshLine)
        guard result == 1 else { return result == 0 }
        if let redraw = TerminalPromptOption.redraw.read(options) {
            state.pointee.flags = (state.pointee.flags & ~3) | UInt16(redraw.tag)
        }
        // Explicit coordinate reports take precedence over emulated arrow keys.
        if let event = TerminalPromptOption.clickEvents.read(options) {
            screen.click.pointee = 1 + UInt8(event.tag)
        } else if let movement = TerminalPromptOption.click.read(options) {
            screen.click.pointee = 3 + UInt8(movement.tag)
        }
        return true
    }
}

nonisolated extension TerminalPromptOption {
    static func status(_ bytes: UnsafeBufferPointer<UInt8>) -> UInt8 {
        guard let value = exitCode.read(bytes) else { return 0 }
        var digits = bytes[value.range]
        let negative = digits.first == 45
        if negative || digits.first == 43 { digits = digits.dropFirst() }
        guard digits.first != 95, digits.last != 95 else { return 0 }
        var number = 0
        for byte in digits where byte != 95 {
            guard (48...57).contains(byte) else { return 0 }
            number = number * 10 + Int(byte - 48)
            guard number <= (negative ? 2_147_483_648 : 2_147_483_647) else { return 0 }
        }
        return UInt8(exactly: negative ? -number : number) ?? 1
    }
}
