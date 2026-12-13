import CoreText

/// The render thread borrows the cells through its next lookup or reset.
/// Each of 256 buckets keeps its eight most recently used runs, oldest first.
nonisolated struct CoreTextShapingSession: ~Copyable {
    let releases: CoreTextReleaseClient
    let fonts: CoreTextRunAttributes
    let row: CoreTextRunBuffers

    private struct Entry {
        var key: UInt64 = 0
        var cells: UnsafeMutablePointer<ShapedCell>?
        var count = 0
    }

    private struct Bucket {
        var entries = InlineArray<8, Entry>(repeating: Entry())
        var count = 0

        mutating func find(_ key: UInt64) -> Entry? {
            var index = count
            while index > 0 {
                index -= 1
                let entry = entries[index]
                if entry.key == key {
                    if index + 1 == count { return entry }
                    while index + 1 < count {
                        entries[index] = entries[index + 1]
                        index += 1
                    }
                    entries[index] = entry
                    return entry
                }
            }
            return nil
        }

        mutating func append(_ entry: Entry) {
            if count == entries.count {
                if entries[0].cells != entry.cells { free(entries[0].cells) }
                for index in 1..<count { entries[index - 1] = entries[index] }
            } else {
                count += 1
            }
            entries[count - 1] = entry
        }
    }

    private static let bucketCount = 256
    private var buckets: UnsafeMutablePointer<Bucket>?
    private var gridID: UInt64?
    private var layoutInput: UnsafeMutableRawPointer?
    private var layoutCapacity = 0
    private var transient: UnsafeMutablePointer<ShapedCell>?
    private let allocate: (Int) -> UnsafeMutableRawPointer?

    init(service: CoreTextReleaseQueue, features: [OpenTypeFeature] = [], allocate: @escaping (Int) -> UnsafeMutableRawPointer? = { malloc($0) }) {
        releases = CoreTextReleaseClient(service: service)
        fonts = CoreTextRunAttributes(features: features, allocate: allocate)
        row = CoreTextRunBuffers(allocate: allocate)
        self.allocate = allocate
    }

    deinit { dispose(); free(layoutInput) }

    private func dispose() {
        free(transient)
        if let buckets {
            for i in 0..<Self.bucketCount {
                for j in 0..<buckets[i].count { free(buckets[i].entries[j].cells) }
            }
            buckets.deinitialize(count: Self.bucketCount)
            free(buckets)
        }
    }

    mutating func reset() {
        dispose()
        transient = nil
        buckets = nil
        gridID = nil
    }

    mutating func cached(grid: UInt64, key: UInt64, result: inout ShapingResult) -> Bool {
        if gridID != grid {
            reset()
            gridID = grid
            return false
        }
        let index = Int(key & UInt64(Self.bucketCount - 1))
        guard let entry = buckets?[index].find(key) else { return false }
        result = .init(cells: entry.cells.map { UnsafePointer($0) }, count: entry.count, hit: true)
        return true
    }

    /// Called immediately after a miss on this renderer thread.
    mutating func shapeMiss(_ run: ShapingRun, result: inout ShapingResult) -> Bool {
        if let transient {
            free(transient)
            self.transient = nil
        }
        let index = Int(run.hash & UInt64(Self.bucketCount - 1))
        if buckets == nil, let memory = allocate(MemoryLayout<Bucket>.stride * Self.bucketCount) {
            buckets = memory.bindMemory(to: Bucket.self, capacity: Self.bucketCount)
            buckets?.initialize(repeating: Bucket(), count: Self.bucketCount)
        }
        let bucket = buckets?.advanced(by: index)
        var entry = Entry(key: run.hash)
        // Core Text asks for storage only after it knows the final glyph count.
        // Reuse an equally sized eviction without retaining oversized buffers.
        func storage(_ count: Int) -> UnsafeMutablePointer<ShapedCell>? {
            entry.count = count
            if let bucket, bucket.pointee.count == 8, bucket.pointee.entries[0].count == count {
                entry.cells = bucket.pointee.entries[0].cells
            } else {
                entry.cells = allocate(count * MemoryLayout<ShapedCell>.stride)?.bindMemory(to: ShapedCell.self, capacity: count)
            }
            return entry.cells
        }

        if let attributes = run.attributes {
            let required = max(1, run.count * 2)
            if required > layoutCapacity {
                let capacity = max(required, layoutCapacity + layoutCapacity / 2)
                guard let memory = realloc(layoutInput, capacity * (MemoryLayout<ShapingUnit>.stride + MemoryLayout<UInt16>.stride)) else {
                    return false
                }
                layoutInput = memory
                layoutCapacity = capacity
            }
            let units = layoutInput!.bindMemory(to: ShapingUnit.self, capacity: layoutCapacity)
            let text = layoutInput!.advanced(by: layoutCapacity * MemoryLayout<ShapingUnit>.stride).bindMemory(to: UInt16.self, capacity: layoutCapacity)
            let count = CoreTextRunPlanner.encode(.init(start: run.units, count: run.count), text: text, units: units)
            let written = CoreTextShaper.shape(text: .init(start: text, count: count), units: units,
                                               attributes: Unmanaged<CFDictionary>.fromOpaque(attributes).takeUnretainedValue(),
                                               releases: releases, storage: storage)
            guard written >= 0 else { return false }
        } else if run.count > 0 {
            guard let cells = storage(run.count) else { return false }
            for index in 0..<run.count {
                let unit = run.units[index]
                cells[index] = .init(x: UInt16(unit.cluster), x_offset: 0, y_offset: 0, glyph_index: unit.codepoint)
            }
        }

        if let bucket {
            bucket.pointee.append(entry)
        } else {
            // The optional table could not be allocated. Return the shape uncached.
            transient = entry.cells
        }
        result = .init(cells: entry.cells.map { UnsafePointer($0) }, count: entry.count, hit: false)
        return true
    }
}
