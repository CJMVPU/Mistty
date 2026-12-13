// Source and destination may have different page capacities and ID assignments.
// Only references committed to a destination cell survive a failed transfer.
nonisolated enum RowCopyError: UInt8, Error {
    case graphemeArena = 1, graphemeMap, hyperlinkMap, hyperlinkStrings, hyperlinkSet, hyperlinkRehash, styleSet, styleRehash

    var capacityDimension: HistoryPageEdit.Dimension {
        switch self {
        case .styleSet: return .styles
        case .graphemeMap, .graphemeArena: return .graphemes
        case .hyperlinkMap, .hyperlinkSet: return .links
        case .hyperlinkStrings: return .strings
        case .styleRehash, .hyperlinkRehash: return .rehash
        }
    }
}

nonisolated struct RowCopySpan {
    let left, end, columns, source_columns: UInt16
}

nonisolated enum RowCopyContents {
    static func copiedHeader(_ incoming: UInt64, replacing old: UInt64, full: Bool) -> UInt64 {
        let offset = UInt64(UInt32.max)
        var header = (incoming & ~offset) | (old & offset)
        if !full {
            let wrapFlags: UInt64 = 3 << 32
            let kept = wrapFlags | EraseRowFlag.managed
            header = (header & ~kept) | (old & kept) | (old & (EraseRowFlag.dirty | EraseRowFlag.placeholder))
        }
        return header
    }

    static func finishWideEdge(_ cells: UnsafeMutablePointer<UInt64>, span: RowCopySpan) {
        if span.end > span.left, span.columns > span.source_columns, span.end == span.source_columns {
            let last = cells + Int(span.end - span.left) - 1
            if last.pointee & CellWord.wide == CellWord.wide { last.pointee &= ~CellWord.wide }
        }
    }

    static func copyPlain(
        from source: UnsafeRawPointer, row: UnsafePointer<UInt64>, to destination: UnsafeMutableRawPointer,
        row targetRow: UnsafeMutablePointer<UInt64>, span: RowCopySpan
    ) {
        let src = source + Int(UInt32(truncatingIfNeeded: row.pointee)) + Int(span.left) * 8
        let dst = destination + Int(UInt32(truncatingIfNeeded: targetRow.pointee)) + Int(span.left) * 8
        let count = Int(span.end - span.left)
        targetRow.pointee = copiedHeader(row.pointee, replacing: targetRow.pointee, full: count == Int(span.columns))
        dst.copyMemory(from: src, byteCount: count * 8)
        finishWideEdge(dst.assumingMemoryBound(to: UInt64.self), span: span)
    }
}

nonisolated struct ScreenRowCopy {
    let destination: UnsafeMutableRawPointer
    let source: UnsafeRawPointer
    let range: ScreenEraseRange
    let sourceColumns: Int
    let sourceGraphemes: PageGraphemes
    let destinationGraphemes: PageGraphemes
    let sourceLinks: PageCellMap<UInt16>
    let destinationLinks: PageHyperlinks
    let styles: PageStyleTransfer
    let links: PageHyperlinkInterner
    let sourceLinkItems: UnsafeRawPointer

    private var samePage: Bool { source == UnsafeRawPointer(destination) }

    func copy(sourceRow: UnsafePointer<UInt64>, to destinationRow: UnsafeMutablePointer<UInt64>) throws(RowCopyError) {
        if samePage && UnsafePointer(destinationRow) == sourceRow { return }
        let header = sourceRow.pointee
        let cells = Int(UInt32(truncatingIfNeeded: destinationRow.pointee))
        let sourceOffset = Int(UInt32(truncatingIfNeeded: header))
        let first = Int(range.left)
        let count = Int(range.end) - first
        if destinationRow.pointee & EraseRowFlag.managed != 0 {
            _ = ScreenRowErase(range: range, memory: destination).run(rows: destinationRow)
        }
        let span = RowCopySpan(left: range.left, end: range.end, columns: range.columns, source_columns: UInt16(sourceColumns))
        if header & EraseRowFlag.managed == 0 {
            RowCopyContents.copyPlain(from: source, row: sourceRow, to: destination, row: destinationRow, span: span)
            return
        }
        destinationRow.pointee = RowCopyContents.copiedHeader(header, replacing: destinationRow.pointee, full: count == Int(range.columns))
        let src = (source + sourceOffset).assumingMemoryBound(to: UInt64.self) + first
        let dst = (destination + cells).assumingMemoryBound(to: UInt64.self) + first
        if header & (EraseRowFlag.hyperlink | EraseRowFlag.grapheme) == 0 {
            try copyStyled(.init(start: src, count: count), to: dst, row: destinationRow)
        } else {
            try copyManaged(.init(start: src, count: count), to: dst, row: destinationRow)
        }
        RowCopyContents.finishWideEdge(dst, span: span)
    }

    private func acquireStyle(_ id: UInt16, previous: (source: UInt16, target: UInt16), count: UInt16) throws(RowCopyError) -> UInt16 {
        let known = samePage ? id : (previous.source == id ? previous.target : 0)
        let result = styles.acquire(id, known: known, count: count)
        if result == -1 { throw .styleSet }
        if result == -2 { throw .styleRehash }
        return UInt16(result)
    }

    private func copyStyled(
        _ words: UnsafeBufferPointer<UInt64>, to target: UnsafeMutablePointer<UInt64>, row: UnsafeMutablePointer<UInt64>
    ) throws(RowCopyError) {
        let mask = UInt64(UInt16.max) << CellWord.styleShift
        var last: (source: UInt16, target: UInt16) = (0, 0)
        var index = 0
        while index < words.count {
            let start = index
            let id = CellWord.style(words[index])
            index += 1
            while index < words.count, CellWord.style(words[index]) == id { index += 1 }
            let length = index - start
            var chosen = id
            if id != 0 {
                // Leave a valid unstyled cell if the destination set is full.
                row.pointee |= EraseRowFlag.styled
                target[start] = words[start] & ~mask
                chosen = try acquireStyle(id, previous: last, count: UInt16(length))
                last = (id, chosen)
            }
            PageStyleTransfer.writeRun(source: words.baseAddress! + start, destination: target + start, count: length, original: id, chosen: chosen)
        }
    }

    private func acquireHyperlink(_ id: UInt16) throws(RowCopyError) -> UInt16 {
        let result = links.retain(sourceBase: .init(mutating: source), sourceItems: sourceLinkItems, id: id)
        switch result {
        case -1: throw .hyperlinkStrings
        case -2: throw .hyperlinkSet
        case -3: throw .hyperlinkRehash
        default: return UInt16(result)
        }
    }

    private func copyManaged(
        _ words: UnsafeBufferPointer<UInt64>, to target: UnsafeMutablePointer<UInt64>, row: UnsafeMutablePointer<UInt64>
    ) throws(RowCopyError) {
        let srcStart = Int(UnsafeRawPointer(words.baseAddress!) - source)
        let dstStart = Int(UnsafeMutableRawPointer(target) - destination)
        let styleMask = UInt64(UInt16.max) << CellWord.styleShift
        var lastStyle: (source: UInt16, target: UInt16) = (0, 0)
        var lastLink: (source: UInt16, target: UInt16) = (0, 0)
        let plainMask = SIMD4<UInt64>(repeating: styleMask | CellWord.hyperlink | 1)
        var index = 0
        while index < words.count {
            let word = words[index]
            // Plain spans between managed cells can be transferred as-is.
            // Any placeholder flag from the source row was copied with its header.
            if word & (styleMask | CellWord.hyperlink | 1) == 0, index + 4 <= words.count {
                let group = UnsafeRawPointer(words.baseAddress! + index).loadUnaligned(as: SIMD4<UInt64>.self)
                if group & plainMask == .zero {
                    UnsafeMutableRawPointer(target + index).storeBytes(of: group, as: SIMD4<UInt64>.self)
                    index += 4
                    continue
                }
            }
            let srcKey = UInt32(srcStart + index * 8)
            let dstKey = UInt32(dstStart + index * 8)
            let hasSuffix = word & CellWord.contentTag == 1
            target[index] = word & ~(styleMask | CellWord.hyperlink | (hasSuffix ? CellWord.contentTag : 0))
            if hasSuffix {
                let suffix = sourceGraphemes.lookup(srcKey)!
                let scalars = (source + Int(suffix.offset)).assumingMemoryBound(to: UInt32.self)
                switch destinationGraphemes.set(dstKey, row: row, codepoints: .init(start: scalars, count: suffix.count), arena: range.arena) {
                case .success: break
                case .mapFull: throw .graphemeMap
                case .arenaFull: throw .graphemeArena
                }
            }
            if word & CellWord.hyperlink != 0 {
                let id = sourceLinks.lookup(srcKey)!
                guard destinationLinks.map.size.pointee < destinationLinks.map.capacity * 80 / 100 else { throw .hyperlinkMap }
                let chosen: UInt16
                if samePage || lastLink.source == id {
                    chosen = samePage ? id : lastLink.target
                    destinationLinks.retain(chosen)
                } else {
                    chosen = try acquireHyperlink(id)
                    lastLink = (id, chosen)
                }
                // The cell was cleared before copying and the page lock
                // keeps the reserved slot available throughout the transfer.
                destinationLinks.attachNew(dstKey, row: row, id: chosen)
            }
            let style = CellWord.style(word)
            if style != 0 {
                row.pointee |= EraseRowFlag.styled
                let chosen = try acquireStyle(style, previous: lastStyle, count: 1)
                lastStyle = (style, chosen)
                target[index] |= UInt64(chosen) << CellWord.styleShift
            }
            let scalarMask = UInt64(0x1fffff) << CellWord.contentShift | 2
            if word & scalarMask == UInt64(0x10eeee) << CellWord.contentShift { row.pointee |= EraseRowFlag.placeholder }
            index += 1
        }
    }
}
