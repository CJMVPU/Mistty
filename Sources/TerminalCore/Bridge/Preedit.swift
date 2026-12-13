/// Clear selection while the previous marked text is still visible to observers.
nonisolated func replaceTerminalPreedit(
    _ slot: UnsafeMutablePointer<TerminalPreedit?>, _ incoming: TerminalPreedit?,
    _ hasText: Bool, _ clearOnTyping: Bool, clear: () -> Void
) {
    if clearOnTyping && (slot.pointee != nil || hasText) { clear() }
    slot.pointee = incoming
}
