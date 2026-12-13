// Link matching uses one UTF-8 subject for the frozen render snapshot. A hard
// newline belongs to the column just past the row; a soft wrap adds no byte.
nonisolated extension RenderTextRow {
    func encode(row: Int, into output: inout PageTextOutput, skipSpacers: Bool = false) throws {
        let prefix = UInt64(row) << 32
        var x = 0
        while x < columns {
            x = try output.ascii(cells, from: x, to: columns, row: row)
            if x == columns { break }
            let point = prefix | UInt64(x)
            let word = cells[x]
            // The second half of a wide character and the wrap spacer
            // carry no bytes in a URL. A NUL there splits the PCRE2 subject.
            if skipSpacers && ContentRow.width(word) >= 2 {
                x += 1
                continue
            }
            try append(ContentRow.scalar(word), at: point, into: &output)
            if word & CellWord.contentTag == 1 {
                let tail = tails[x]
                for scalar in UnsafeBufferPointer(start: tail.scalars, count: tail.count) {
                    try append(scalar, at: point, into: &output)
                }
            }
            x += 1
        }
        if !wraps { try output.byte(10, at: prefix | UInt64(columns)) }
    }

    private func append(_ scalar: UInt32, at point: UInt64, into output: inout PageTextOutput) throws {
        guard scalar <= 0x10ffff else { throw PageTextOutput.Failure.write }
        try output.scalar(scalar, at: point)
    }
}
