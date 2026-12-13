import Synchronization

/// Both arrays are immutable snapshots. Page pointers identify rows together
/// with their serial number and are never dereferenced by the renderer.
nonisolated struct PaneHighlights: Sendable {
    var matches: [SearchPaintChunk] = []
    var selected: [SearchPaintChunk] = []
}

nonisolated final class PaneSearchResults: Sendable {
    private let pending = Mutex<PaneHighlights?>(nil)

    func publish(_ snapshot: PaneHighlights) {
        let old = pending.withLock { current in
            let old = current
            current = snapshot
            return old
        }
        withExtendedLifetime(old) {}
    }

    func take() -> PaneHighlights? {
        pending.withLock { current in
            defer { current = nil }
            return current
        }
    }
}
