import GhosttyKit

typealias PreeditCell = ghostty_preedit_cell_s
typealias PreeditLayout = ghostty_preedit_layout_s
typealias CompositionGeometry = ghostty_composition_geometry_s

public nonisolated func retainTerminalPreedit(_ owner: UnsafeMutableRawPointer) -> UnsafeMutableRawPointer {
    Unmanaged<TerminalPreedit>.fromOpaque(owner).retain().toOpaque()
}

public nonisolated func releaseTerminalPreedit(_ owner: UnsafeMutableRawPointer) {
    Unmanaged<TerminalPreedit>.fromOpaque(owner).release()
}

public nonisolated func layoutTerminalPreedit(_ owner: UnsafeMutableRawPointer, _ start: UInt16, _ last: UInt16) -> ghostty_preedit_layout_s {
    Unmanaged<TerminalPreedit>.fromOpaque(owner).takeUnretainedValue().layout(start: Int(start), last: Int(last))
}

/// Retain before releasing because frames and the next update can refer to the same object.
nonisolated func replaceTerminalPreedit(
    _ slot: UnsafeMutablePointer<UnsafeMutableRawPointer?>, _ incoming: UnsafeMutableRawPointer?,
    _ hasText: Bool, _ clearOnTyping: Bool, clear: () -> Void
) {
    let old = slot.pointee
    if clearOnTyping && (old != nil || hasText) { clear() }
    slot.pointee = incoming.map(retainTerminalPreedit)
    if let old { releaseTerminalPreedit(old) }
}
