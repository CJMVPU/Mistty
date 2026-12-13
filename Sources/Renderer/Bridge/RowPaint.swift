nonisolated extension TerminalRowPaint {
    static let defaultColor = UInt32(TerminalLimits.rowDefault)
    static let cellForeground = UInt32(TerminalLimits.rowCellForeground)
    static let cellBackground = UInt32(TerminalLimits.rowCellBackground)
}

nonisolated func drawPreedit(_ layout: PreeditLayout, _ row: UInt16, _ color: UInt32, _ storage: UnsafePointer<PreeditDraw>) {
    TerminalRowInstances.drawPreedit(layout, row: row, color: color, storage: storage.pointee)
}
