// A destination stays private until every row has been copied. Only the
// successful commit can change the live chain, tracked positions or source.
nonisolated struct HistoryPageEdit {
    enum Outcome: UInt8 { case unchanged, committed, outOfMemory, outOfSpace, copyFailed }
    enum Dimension: UInt8 { case styles, graphemes, links, strings, rehash, split }

    let edit: UnsafeMutablePointer<HistoryEditDescriptor>
    private var descriptor: HistoryEditDescriptor { edit.pointee }
    let pages: HistoryPageChain
    let input: HistoryPageView

    init(edit: UnsafeMutablePointer<HistoryEditDescriptor>) {
        self.edit = edit
        pages = HistoryPageChain(context: edit.pointee.storage)
        input = pages.view(edit.pointee.source)
    }
    private var rowCount: UInt16 { input.rows.pointee }

    func compact(retained: Int) -> Outcome {
        let capacity = input.exactCapacity
        guard PageStoreLayout(capacity).regions.total < retained else { return .unchanged }
        return copy(capacity, exact: true)
    }

    func adjust(_ dimension: Dimension, at row: UInt16 = 0) -> Outcome {
        let capacity = pages.header(descriptor.source).pointee.capacity
        let defaults = HistoryCapacity.empty
        let limit = descriptor.maximum_page_bytes
        switch dimension {
        case .split:
            guard rowCount > 1 else { return .outOfSpace }
            guard row > 0 else { return .unchanged }
            return copy(capacity, splitAt: row)
        case .rehash: return copy(capacity)
        case .styles: return grow(capacity, field: \.styles, initial: defaults.styles, used: UInt64(input.styles.ledger.pointee.living), limit: limit)
        case .graphemes: return grow(capacity, field: \.grapheme_bytes, initial: defaults.grapheme_bytes, used: input.graphemeBytes, limit: limit)
        case .links: return grow(capacity, field: \.hyperlink_bytes, initial: defaults.hyperlink_bytes, used: 0, limit: limit)
        case .strings: return grow(capacity, field: \.string_bytes, initial: defaults.string_bytes, used: 0, limit: limit)
        }
    }

    private func grow<T: FixedWidthInteger & UnsignedInteger>(
        _ capacity: HistoryCapacity, field: WritableKeyPath<HistoryCapacity, T>, initial: T, used: UInt64, limit: Int
    ) -> Outcome {
        let old = capacity[keyPath: field]
        guard old < T.max else { return .outOfSpace }
        var next = capacity
        next[keyPath: field] = old == 0 ? initial : T(clamping: UInt64(old) * 2)
        guard PageStoreLayout(next).regions.total <= limit else { return .outOfSpace }

        // Use the density of live rows to avoid repeatedly copying a partially
        // filled page. Bound speculative capacity both by growth and byte cost.
        if used > 0 && rowCount > 0 {
            let density = used * UInt64(capacity.rows) / UInt64(rowCount)
            let projected = T(clamping: min(density + density / 4, UInt64(old) * 32))
            if projected > next[keyPath: field] {
                var candidate = next
                candidate[keyPath: field] = projected
                if PageStoreLayout(candidate).regions.total <= limit { next = candidate }
            }
        }
        return copy(next)
    }

    private func copy(_ capacity: HistoryCapacity, exact: Bool = false, splitAt row: UInt16? = nil) -> Outcome {
        let source = descriptor.source!
        let end = rowCount
        guard let target = pages.acquire(ScreenPageHeader.layout(capacity), exact: exact, serial: &descriptor.grid.pointee.page_serial,
                                         total: descriptor.grid.pointer(to: \.page_size)) else { return .outOfMemory }
        let destination = pages.view(target)
        do {
            try destination.copyRows(from: input, start: row ?? 0, end: end, suffix: row != nil)
        } catch {
            pages.release(target, mode: .reclaim, total: descriptor.grid.pointer(to: \.page_size))
            if exact { return .unchanged }
            return row == nil ? .copyFailed : .outOfSpace
        }

        if let row {
            input.retire(from: row, end: end)
            source.pointee.serial = descriptor.grid.pointee.page_serial
            descriptor.grid.pointee.page_serial += 1
            PageChain.split(&descriptor.grid.pointee.pages, page: source, at: row, tail: target, pins: &descriptor.grid.pointee.tracked_pins)
        } else {
            PageChain.replace(&descriptor.grid.pointee.pages, page: source, with: target, pins: &descriptor.grid.pointee.tracked_pins)
            pages.release(source, mode: .reclaim, total: descriptor.grid.pointer(to: \.page_size))
        }
        HistoryRowCount.mark(&descriptor.grid.pointee.page_compression.activity_serial)
        edit.pointee.result = target
        return .committed
    }
}
