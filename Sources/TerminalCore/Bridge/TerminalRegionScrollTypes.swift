nonisolated extension TerminalScrollJournal {
    func record(_ rectangle: ScrollRect, rows: Int32) {
        events[Int(serial.pointee & UInt64(mask))] = .init(rect: rectangle, rows: rows)
        serial.pointee &+= 1
    }
}
