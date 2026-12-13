extension TerminalRuntime {
    /// Owned native values from one effective config (app or surface scope).
    /// Old snapshots remain valid after reload and after freeing the C handle.
    nonisolated struct WindowConfig: Sendable, Equatable {
        let positionX: Int16?
        let positionY: Int16?
        let stepResize: Bool
        let focusFollowsMouse: Bool
        let maximize: Bool
        let titleFontFamily: String?
    }
}
