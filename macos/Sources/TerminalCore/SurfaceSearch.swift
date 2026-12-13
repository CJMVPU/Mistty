nonisolated enum SurfaceSearchAction: UInt8 { case query, next, previous, clear, dismiss }
nonisolated enum SurfaceSearchResult: UInt8 { case unchanged, performed, stopped, outOfMemory, deliveryFailed }

/// Page identity is a value. The renderer checks both address and serial
/// before mapping a highlight to rows, and never borrows live page storage.
nonisolated struct SearchPaintChunk: Sendable, Equatable {
    let node: UInt
    var serial: UInt64
    let start: UInt16
    let end: UInt16
    let left: UInt16
    let right: UInt16
    let last: Bool
}
