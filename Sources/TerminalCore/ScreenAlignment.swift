// DECALN preserves only the current foreground and background. Erase every
// active row first so page-local managed entries are reusable when the pen
// crosses onto that page to install the alignment pattern.
nonisolated extension ActiveScreenCursor {
    func alignScreen(geometry: UnsafeMutablePointer<TerminalGeometry>, modes: UnsafeMutablePointer<TerminalModeStorage>,
                     revision: UnsafeMutablePointer<UInt64>) -> CapacityStatus {
        let previous = cursor.pointee.style
        cursor.pointee.style = [previous[0], previous[1], previous[2], previous[3], 0, 0, 0]
        let status = setStyle(nil)
        guard status == .success else {
            cursor.pointee.style = previous
            bindStyle(.restoring)
            return status
        }
        geometry.pointee.resetMargins()
        modes.pointee.set(.origin, enabled: false)
        cursor.pointee.pending_wrap = 0
        position(x: 0, y: 0)

        let height = geometry.pointee.rows
        clearRows(from: pin, through: activeRow(height - 1), blank: 0, selective: false, revision: revision)
        var remaining = height
        while remaining > 0 {
            let page = ScalarPage(self.page(pin))
            let cols = page.header.pointee.size.cols
            let count = min(remaining, page.header.pointee.size.rows - pin.y)
            let style = cursor.pointee.style_id
            let cell = UInt64(UInt8(ascii: "E")) << CellWord.contentShift | UInt64(style) << CellWord.styleShift
            for row in 0..<Int(count) {
                let header = cursor.pointee.page_row + row
                let offset = UInt32(truncatingIfNeeded: header.pointee)
                (page.base + Int(offset)).assumingMemoryBound(to: UInt64.self).update(repeating: cell, count: Int(cols))
                if style != 0 {
                    page.styles.transfer(from: 0, to: style, count: cols)
                    header.pointee |= EraseRowFlag.styled
                }
            }
            remaining -= count
            if remaining > 0 { vertical(Int32(count)) }
        }
        position(x: 0, y: 0)
        return .success
    }
}
