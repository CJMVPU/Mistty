nonisolated func minimumHistoryBytes(_ pageSize: Int, _ capacity: UInt16, _ rows: UInt16) -> Int {
    // A viewport can span two partial pages even when all rows fit in one.
    let pages = max(1, (Int(rows) + Int(capacity) - 1) / Int(capacity))
    return (pages + 1) * pageSize
}
