// Pattern-defeating quicksort adapted from Zig std.sort, copyright (c) Zig contributors.
// MIT license text: Dependencies/Sorting/README.md.
// Font fallback and the CLI theme catalog both expose the partition order of equal keys.
nonisolated struct PatternDefeatingSort<Element> {
    let elements: UnsafeMutableBufferPointer<Element>
    let precedes: (Element, Element) -> Bool

    private func ordered(_ lhs: Int, _ rhs: Int) -> Bool { precedes(elements[lhs], elements[rhs]) }

    func sort() {
        guard elements.count > 1 else { return }
        var pending = [(0, elements.count, floorPowerOfTwo(elements.count) + 1)]
        while let next = pending.popLast() {
            var (low, high, limit) = next
            var balanced = true
            var partitioned = true
            while high - low > 24 {
                guard limit > 0 else { heapSort(low, high); break }
                if !balanced {
                    scatter(low, high)
                    limit -= 1
                }
                let length = high - low
                let stride = length / 4
                let mid = low + 2 * stride
                var swaps = 0
                if length >= 50 {
                    for i in [mid - stride, mid, mid + stride] {
                        swaps += sortThree(i - 1, i, i + 1)
                    }
                }
                swaps += sortThree(mid - stride, mid, mid + stride)
                var pivot = mid
                if swaps == 12 {
                    elements[low..<high].reverse()
                    pivot = high - 1 - (mid - low)
                }
                if balanced && partitioned && (swaps == 0 || swaps == 12) && mostlySorted(low, high) { break }
                if low > 0 && !ordered(low - 1, pivot) {
                    low = partition(low, high, pivot, equal: true).index
                    continue
                }

                let cut = partition(low, high, pivot, equal: false)
                partitioned = cut.alreadyPartitioned
                let left = cut.index - low
                let right = high - cut.index
                balanced = min(left, right) >= length / 8
                if left < right {
                    pending.append((low, cut.index, limit))
                    low = cut.index + 1
                } else {
                    pending.append((cut.index + 1, high, limit))
                    high = cut.index
                }
            }
            if high - low <= 24 {
                for i in low..<high { insertLeft(i, low) }
            }
        }
    }

    private func floorPowerOfTwo(_ n: Int) -> Int {
        1 << (Int.bitWidth - 1 - n.leadingZeroBitCount)
    }

    private func insertLeft(_ index: Int, _ low: Int) {
        var i = index
        while i > low && ordered(i, i - 1) {
            elements.swapAt(i, i - 1)
            i -= 1
        }
    }

    private func sortThree(_ first: Int, _ second: Int, _ third: Int) -> Int {
        var swaps = 0
        for (a, b) in [(first, second), (second, third), (first, second)] where ordered(b, a) {
            elements.swapAt(a, b)
            swaps += 1
        }
        return swaps
    }

    private func partition(_ low: Int, _ high: Int, _ pivot: Int, equal: Bool) -> (index: Int, alreadyPartitioned: Bool) {
        elements.swapAt(low, pivot)
        let split = elements[low]
        var left = low + 1
        var right = high - 1
        var ordered = true
        while true {
            while left <= right && (equal ? !precedes(split, elements[left]) : precedes(elements[left], split)) { left += 1 }
            while left <= right && (equal ? precedes(split, elements[right]) : !precedes(elements[right], split)) { right -= 1 }
            if left > right { break }
            elements.swapAt(left, right)
            ordered = false
            left += 1
            right -= 1
        }
        if equal { return (left, ordered) }
        elements.swapAt(low, right)
        return (right, ordered)
    }

    private func mostlySorted(_ low: Int, _ high: Int) -> Bool {
        var i = low + 1
        for _ in 0..<5 {
            while i < high && !ordered(i, i - 1) { i += 1 }
            if i == high { return true }
            if high - low < 50 { return false }
            elements.swapAt(i, i - 1)
            insertLeft(i - 1, low)
            var j = i + 1
            while j < high && ordered(j, j - 1) {
                elements.swapAt(j, j - 1)
                j += 1
            }
        }
        return false
    }

    private func scatter(_ low: Int, _ high: Int) {
        let length = high - low
        let mask = UInt64(floorPowerOfTwo(length - 1) * 2 - 1)
        let middle = low + (length / 4) * 2
        var random = UInt64(length)
        for i in (middle - 1)...(middle + 1) {
            random ^= random << 13
            random ^= random >> 7
            random ^= random << 17
            let offset = Int(random & mask)
            elements.swapAt(i, low + (offset >= length ? offset - length : offset))
        }
    }

    private func heapSort(_ low: Int, _ high: Int) {
        func sift(_ root: Int, until end: Int) {
            var i = root
            while true {
                var child = low + 2 * (i - low) + 1
                guard child < end else { return }
                if child + 1 < end && ordered(child, child + 1) { child += 1 }
                guard !ordered(child, i) else { return }
                elements.swapAt(i, child)
                i = child
            }
        }
        for i in (low..<(low + (high - low) / 2)).reversed() { sift(i, until: high) }
        for i in (low..<high).reversed() {
            elements.swapAt(low, i)
            sift(low, until: i)
        }
    }
}
