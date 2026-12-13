/// Clear selection while the previous marked text is still visible to observers.
nonisolated func replaceTerminalPreedit(
    _ frame: SessionFrameInput, _ incoming: TerminalPreedit?,
    _ hasText: Bool, _ clearOnTyping: Bool, clear: () -> Void
) {
    if clearOnTyping && (frame.preedit != nil || hasText) { clear() }
    frame.preedit = incoming
}
