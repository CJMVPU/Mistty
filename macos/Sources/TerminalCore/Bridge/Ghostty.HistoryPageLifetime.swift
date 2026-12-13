import GhosttyKit

typealias HistoryPoolBinding = ghostty_page_pool_binding_s
typealias HistoryPagePools = ghostty_page_lifetime_s

typealias HistoryNodeStorage = ghostty_history_node_storage_s

typealias HistoryRowEdit = ghostty_history_row_edit_s

nonisolated func minimumHistoryBytes(_ pageSize: Int, _ capacity: UInt16, _ rows: UInt16) -> Int {
    // A viewport can span two partial pages even when all rows fit in one.
    let pages = max(1, (Int(rows) + Int(capacity) - 1) / Int(capacity))
    return (pages + 1) * pageSize
}

typealias HistoryClone = ghostty_history_clone_s
