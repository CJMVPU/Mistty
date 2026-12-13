import CoreText
import Darwin
import Testing
@testable import Mistty

struct CoreTextShapingSessionTests {
    @Test func rowBuffersSurviveFailedGrowthAndRemainReusable() throws {
        var permitted = true
        let buffers = CoreTextRunBuffers { permitted ? malloc($0) : nil }
        let row = try #require(buffers.prepare(columns: 2))
        let scalars = try #require(buffers.prepare(scalars: 3))
        row.columns[1].scalar = 0x1f600
        row.spans[1].columns = 2
        scalars[2] = .init(codepoint: 0x301, cluster: 1)
        permitted = false
        #expect(buffers.prepare(columns: 3) == nil)
        #expect(buffers.prepare(scalars: 4) == nil)
        #expect(buffers.prepare(columns: 0) == nil)
        #expect(buffers.prepare(columns: Int.max) == nil)
        #expect(buffers.prepare(scalars: Int.max) == nil)
        let reused = try #require(buffers.prepare(columns: 2))
        #expect(reused.columns == row.columns && reused.spans == row.spans)
        #expect(reused.columns[1].scalar == 0x1f600 && reused.spans[1].columns == 2)
        #expect(buffers.prepare(scalars: 3) == scalars && scalars[2].codepoint == 0x301)
        permitted = true
        #expect(buffers.prepare(columns: 3) != nil)
        #expect(buffers.prepare(scalars: 4) != nil)
    }

    @Test func openTypeFeatureListRecoversAtCommasAndPreservesOverrideOrder() throws {
        let text = "  kern, kern on , +kern, \"kern\" = 1,kern OFF, -'kern', \"kern\"=0,aalt=2,'aalt'\t2," +
            "aalt=2x,toolong,sht,-kern 1,-kern on,aalt=o,aalt=ofn,last"
        var features: [OpenTypeFeature] = []
        try Array(text.utf8).withUnsafeBufferPointer { try OpenTypeFeature.read($0, into: &features) }
        #expect(features == Array(repeating: .init(tag: "kern", value: 1), count: 4) +
            Array(repeating: .init(tag: "kern", value: 0), count: 3) +
            [.init(tag: "aalt", value: 2), .init(tag: "aalt", value: 2), .init(tag: "last", value: 1)])
    }

    @Test func runAttributesBorrowEachFaceOnceAndRecoverFromCacheAllocationFailure() throws {
        var permitted = true
        var reads = 0
        let attributes = CoreTextRunAttributes(features: [.init(tag: "liga", value: 0)]) { permitted ? malloc($0) : nil }
        let releases = CoreTextReleaseClient(service: CoreTextReleaseQueue())
        let font = CTFontCreateWithName("Menlo" as CFString, 16, nil)
        func load() -> (CTFont, Bool)? {
            reads += 1
            return (font, false)
        }
        let first = try #require(attributes.attributes(grid: 1, slot: 2, releases: releases, load: load))
        #expect(attributes.attributes(grid: 1, slot: 2, releases: releases, load: load) === first)
        permitted = false
        #expect(attributes.attributes(grid: 1, slot: 200, releases: releases, load: load) == nil)
        #expect(attributes.attributes(grid: 1, slot: 2, releases: releases, load: load) === first)
        #expect(reads == 1)
        permitted = true
        #expect(attributes.attributes(grid: 1, slot: 200, releases: releases, load: load) != nil)
        let next = try #require(attributes.attributes(grid: 2, slot: 2, releases: releases, load: load))
        #expect(next !== first && reads == 3)
        #expect((next as NSDictionary)[kCTFontAttributeName] != nil)
        releases.endFrame()
    }

    @Test func missingFirstGraphemeMarkStopsCandidateSearchBeforeReplacingTheCell() throws {
        var cache = FontMatchTable()
        let reserved = cache.reserveMatch()
        try #require(reserved)
        defer { free(cache.slots) }
        // The primary is valid index zero. The final mark has a face that
        // could cover everything, but the preceding mark has no face.
        cache.publish(.init(scalar: 65, style: 2, presentation: 2), index: 0)
        cache.publish(.init(scalar: 0x301, style: 2, presentation: 0), index: -1)
        cache.publish(.init(scalar: 0x327, style: 2, presentation: 0), index: 65_535)
        cache.publish(.init(scalar: 0xfffd, style: 2, presentation: 2), index: 12)
        cache.publish(.init(scalar: 0xfffd, style: 0, presentation: 2), index: 12)
        let marks: [UInt32] = [0xffe0_fe0f, 0x301, 0x327]
        try withUnsafePointer(to: &cache) { table in
            struct Fonts: RowFontSource {
                let table: UnsafePointer<FontMatchTable>
                func matchFace(_ request: FontMatch) -> Int32 { table.pointee.lookup(request) }
                func coversGlyph(_ index: UInt16, _ scalar: UInt32, _ mode: UInt8) -> Bool { index == 65_535 }
            }
            let fonts = Fonts(table: table)
            try marks.withUnsafeBufferPointer { marks in
                var cell = RunColumn()
                cell.scalar = 65
                cell.grapheme = true
                cell.marks = marks.baseAddress
                cell.mark_count = marks.count
                let result = try #require(fonts.resolve(cell, style: 2))
                #expect(result.face == 12)
                #expect(result.replacement == 0xfffd)
                // A load error must abort the row, even if a replacement could render.
                #expect(fonts.resolve(cell, style: 0) == nil)
            }
        }
    }

    private func sprite(_ session: inout CoreTextShapingSession, key: UInt64, scalar: UInt32, grid: UInt64 = 1) throws -> ShapingResult {
        var unit = ShapingUnit(codepoint: scalar, cluster: 2)
        var output = ShapingResult()
        if session.cached(grid: grid, key: key, result: &output) { return output }
        let ok = withUnsafePointer(to: &unit) { units in
            let run = ShapingRun(hash: key, attributes: nil, units: units, count: scalar == 0 ? 0 : 1)
            return session.shapeMiss(run, result: &output)
        }
        try #require(ok)
        return output
    }

    @Test func boundedBucketsPromoteHitsAndReuseEqualSizeEvictions() throws {
        var allocations = 0
        var session = CoreTextShapingSession(service: .init()) { bytes in
            allocations += 1
            return malloc(bytes)
        }
        for i in 0..<8 {
            let cold = try sprite(&session, key: UInt64(i * 256), scalar: UInt32(i + 1))
            #expect(!cold.hit)
            #expect(cold.cells.pointee.x == 2)
        }
        #expect(allocations == 9)
        let promoted = try sprite(&session, key: 0, scalar: 1)
        #expect(promoted.hit)
        for _ in 0..<100 {
            let repeated = try sprite(&session, key: 0, scalar: 1)
            #expect(repeated.hit && repeated.cells == promoted.cells)
        }
        let added = try sprite(&session, key: 2048, scalar: 9)
        #expect(!added.hit)
        #expect(added.cells.pointee.glyph_index == 9)
        #expect(try sprite(&session, key: 0, scalar: 1).hit)
        #expect(try !sprite(&session, key: 256, scalar: 2).hit)
        #expect(allocations == 9)
        let changed = try sprite(&session, key: 0, scalar: 42, grid: 2)
        #expect(!changed.hit)
        #expect(changed.cells.pointee.glyph_index == 42)
        #expect(allocations == 11)
    }

    @Test func optionalTableFailureStillReturnsCellsAndEmptyRunsCanBeCached() throws {
        var session = CoreTextShapingSession(service: .init()) { $0 > 1024 ? nil : malloc($0) }
        for _ in 0..<2 {
            let uncached = try sprite(&session, key: 0, scalar: 77)
            #expect(!uncached.hit)
            #expect(uncached.count == 1 && uncached.cells.pointee.glyph_index == 77)
        }
        var regular = CoreTextShapingSession(service: .init())
        let empty = try sprite(&regular, key: 0, scalar: 0)
        #expect(!empty.hit && empty.count == 0)
        let cached = try sprite(&regular, key: 0, scalar: 0)
        #expect(cached.hit && cached.count == 0)
    }
}

extension CoreTextShapingSessionTests {
    @Test func supplementaryScalarsAndCombiningMarksKeepRelativeClusters() {
        let scalars: [ShapingUnit] = [
            .init(codepoint: 0x1fb70, cluster: 3), .init(codepoint: 0x61, cluster: 5), .init(codepoint: 0x301, cluster: 5)
        ]
        var text = [UInt16](repeating: 0, count: 6)
        var units = [ShapingUnit](repeating: .init(), count: 6)
        let count = scalars.withUnsafeBufferPointer { CoreTextRunPlanner.encode($0, text: &text, units: &units) }
        #expect(Array(text.prefix(count)) == [0xd83e, 0xdf70, 0x61, 0x301])
        #expect(units.prefix(count).map(\.codepoint) == [0x1fb70, 0, 0x61, 0x301])
        #expect(units.prefix(count).map(\.cluster) == [3, 3, 5, 5])
    }
}
