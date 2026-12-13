import Darwin
import Synchronization

nonisolated enum ScreenPageMemory {
    // On supported Apple Silicon targets the packed row and cell each occupy
    // eight bytes. The cell array starts at an L1 cache line boundary.
    static let word = MemoryLayout<UInt64>.stride
    static let cellAlignment = 128
    static let pageSize = Int(getpagesize())
    private static let nextAddress = Atomic<UInt>(0)

    static func align(_ value: Int, to alignment: Int) -> Int {
        (value + alignment - 1) & -alignment
    }

    @inline(__always)
    static func layout(
        columns: UInt16, rows: UInt16, stores: ScreenPageStores
    ) -> ScreenPageLayout {
        var layout = ScreenPageLayout()
        layout.row_bytes = Int(rows) * word
        layout.cells = align(layout.row_bytes, to: cellAlignment)
        layout.cell_bytes = Int(rows) * Int(columns) * word
        layout.styles = layout.cells + layout.cell_bytes
        layout.grapheme_allocator = align(layout.styles + stores.styles.total_size, to: 8)
        layout.grapheme_map = align(layout.grapheme_allocator + stores.grapheme_allocator.total_size, to: 8)
        layout.strings = align(layout.grapheme_map + stores.grapheme_map.total_size, to: 8)
        layout.hyperlinks = align(layout.strings + stores.strings.total_size, to: 8)
        layout.hyperlink_map = align(layout.hyperlinks + stores.hyperlinks.total_size, to: 4)
        let end = layout.hyperlink_map + stores.hyperlink_map.total_size
        layout.total = align(end, to: 16_384)
        return layout
    }

    static func initializeRows(
        _ headers: UnsafeMutablePointer<UInt64>, count: UInt16, columns: UInt16, cells: UInt32
    ) {
        let stride = UInt64(columns) * UInt64(word)
        for index in 0..<Int(count) {
            headers[index] = UInt64(cells) + UInt64(index) * stride
        }
    }

    // Mach displays the supplied tag in vmmap. Direct Page allocations use
    // an untagged anonymous mapping. Pool requests share the next-address hint.
    static func map(bytes: Int, alignment: Int, tag: UInt8) -> UnsafeMutableRawPointer? {
        guard bytes > 0, bytes < Int.max - pageSize, alignment > 0 else { errno = ENOMEM; return nil }
        let length = align(bytes, to: pageSize)
        let slack = max(0, alignment - pageSize)
        guard slack <= Int.max - length else { errno = ENOMEM; return nil }
        let mapped = slack <= length - bytes ? length : length + slack
        let hint = tag == 0 ? 0 : nextAddress.load(ordering: .relaxed)
        let descriptor = tag == 0 ? -1 : Int32(bitPattern: UInt32(tag) << 24)
        let base = mmap(UnsafeMutableRawPointer(bitPattern: hint), mapped, PROT_READ | PROT_WRITE,
                        MAP_PRIVATE | MAP_ANON, descriptor, 0)
        guard let base, base != MAP_FAILED else { return nil }
        let address = Int(bitPattern: base)
        let aligned = align(address, to: alignment)
        let prefix = aligned - address
        let start = base + prefix
        if prefix > 0 { unmap(base, bytes: prefix) }
        let suffix = mapped - prefix - length
        if suffix > 0 { unmap(start + length, bytes: suffix) }
        if tag != 0 {
            _ = nextAddress.compareExchange(expected: hint, desired: UInt(bitPattern: start + length), ordering: .relaxed)
        }
        return start
    }

    static func resize(_ base: UnsafeMutableRawPointer, from bytes: Int, to newBytes: Int) -> Bool {
        guard newBytes > 0, newBytes < Int.max - pageSize else { return false }
        let length = align(bytes, to: pageSize)
        let newLength = align(newBytes, to: pageSize)
        guard newLength <= length else { return false }
        if newLength < length { unmap(base + newLength, bytes: length - newLength) }
        return true
    }

    // FREE_REUSABLE drops physical pages from the process footprint but can
    // preserve their contents. Pool reuse promises a zero dirty prefix.
    static func discard(_ base: UnsafeMutableRawPointer, bytes: Int, dirty: Int, clear: Bool) -> Int32 {
        if clear { memset(base, 0, dirty) }
        if madvise(base, bytes, MADV_FREE_REUSABLE) == 0 { return 0 }
        let error = errno
        if clear { _ = madvise(base, bytes, MADV_FREE) }
        return error
    }

    static func reuse(_ base: UnsafeMutableRawPointer, bytes: Int) -> Int32 {
        madvise(base, bytes, MADV_FREE_REUSE) == 0 ? 0 : errno
    }

    static func unmap(_ base: UnsafeMutableRawPointer, bytes: Int) {
        let status = munmap(base, bytes)
        precondition(status == 0, "Invalid terminal page mapping")
    }
}
