import Foundation

/// Immutable marked text shared by the main thread and in-flight renderer frames.
/// Column and UTF-16 prefixes allow both sides to locate a visible suffix without
/// rescanning a long composition on every caret query or draw.
nonisolated final class TerminalPreedit {
    private let storage: UnsafeMutablePointer<PreeditCell>
    let count: Int
    let utf16Length: Int
    let width: Int

    init?(_ text: String) {
        let capacity = text.unicodeScalars.count
        guard capacity > 0, let raw = calloc(capacity, MemoryLayout<PreeditCell>.stride) else { return nil }
        let cells = raw.bindMemory(to: PreeditCell.self, capacity: capacity)
        var count = 0, units = 0, columns = 0
        for scalar in text.unicodeScalars {
            let value = scalar.value
            let width = Int(TerminalGrapheme.property(of: value) & 3)
            if width > 0 {
                (cells + count).initialize(to: .init(utf16_offset: units, column: columns, codepoint: value, wide: width > 1))
                count += 1
                columns += min(width, 2)
            }
            units += value > 0xffff ? 2 : 1
        }
        guard count > 0 else { free(raw); return nil }
        self.storage = cells
        self.count = count
        self.width = columns
        self.utf16Length = units
    }

    deinit {
        storage.deinitialize(count: count)
        free(storage)
    }

    /// Include the first scalar that crosses the remaining right margin, then
    /// shift the suffix left to fit. A lone wide glyph in a one-column grid clips.
    func layout(start: Int, last: Int) -> PreeditLayout {
        let remaining = last - start + 1
        var first = 0
        if width > remaining {
            first = max(0, firstIndex { $0.column >= width - remaining } - 1)
        }
        let cells = width - storage[first].column
        let left = max(0, min(start, last + 1 - cells))
        // At the left edge a wide glyph can cross the right edge too. Keep
        // its visible part and hand the renderer only glyphs that start on-screen.
        let limit = cells <= last + 1 ? count : firstIndex { $0.column - storage[first].column >= last + 1 }
        return .init(cells: UnsafePointer(storage + first), count: limit - first,
                     start: UInt16(left), end: UInt16(min(last, left + cells - 1)))
    }

    func caret(at offset: Int, start: Int, last: Int) -> Int {
        guard (0...utf16Length).contains(offset) else { return start }
        let visible = layout(start: start, last: last)
        let next = firstIndex { offset < $0.utf16_offset + ($0.codepoint > 0xffff ? 2 : 1) }
        let column = next == count ? width : storage[next].column
        return min(last + 1, Int(visible.start) + max(0, column - visible.cells!.pointee.column))
    }

    private func firstIndex(where matches: (PreeditCell) -> Bool) -> Int {
        var lo = 0, hi = count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if matches(storage[mid]) { hi = mid } else { lo = mid + 1 }
        }
        return lo
    }

    static func rect(_ metrics: CompositionGeometry, text: TerminalPreedit?, offset: Int?, insertion: Bool) -> CGRect {
        let column = Int(metrics.cursor_x)
        let cellWidth = Double(metrics.cell_width), cellHeight = Double(metrics.cell_height)
        // AppKit consumes the marked span in backing pixels but the candidate
        // anchor and height in view points.
        let width = min(Double(text?.width ?? 0) * cellWidth,
                        max(0, Double(metrics.terminal_width) - Double(column + 1) * cellWidth))
        let caret: Int
        if let offset, let text, !insertion || width > 0 {
            caret = text.caret(at: offset, start: column, last: Int(metrics.columns) - 1)
        } else {
            caret = column
        }
        let x = Double(metrics.left) + (Double(caret) + 0.5) * cellWidth
        let y = Double(metrics.top) + (Double(metrics.cursor_y) + 1) * cellHeight
        let scaleY = Double(metrics.scale_y)
        let origin = CGPoint(x: CGFloat(x / Double(metrics.scale_x)), y: CGFloat(y / scaleY))
        let size = CGSize(width: insertion ? .zero : CGFloat(width), height: CGFloat(cellHeight / scaleY))
        return CGRect(origin: origin, size: size)
    }
}
