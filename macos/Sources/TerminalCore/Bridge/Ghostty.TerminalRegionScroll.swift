import GhosttyKit

typealias TerminalScrollFields = ghostty_terminal_scroll_s
typealias TerminalScrollJournal = ghostty_scroll_journal_s

nonisolated extension ghostty_scroll_journal_s {
    func record(_ rectangle: ghostty_scroll_rect_s, rows: Int32) {
        events[Int(serial.pointee & UInt64(mask))] = .init(rect: rectangle, rows: rows)
        serial.pointee &+= 1
    }
}
