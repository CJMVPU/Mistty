import CoreText
import Foundation
import Testing
@testable import Mistty

struct CoreTextFontCollectionTests {
    @Test func rasterResourcesFailCleanlyAndRetireTogether() throws {
        for boundary in 0..<4 {
            var allocation = 0
            let failed = FontRasterResources(atlasSize: 8, allocate: { count, stride in
                defer { allocation += 1 }
                return allocation == boundary ? nil : calloc(count, stride)
            })
            #expect(failed == nil && allocation == boundary + 1)
        }
        #expect(FontRasterResources(atlasSize: UInt32.max) == nil)
        var first = FontRasterResources(atlasSize: 8)
        let second = try #require(FontRasterResources(atlasSize: 8))
        weak let plane = first?.grayscale
        weak let cache = first?.glyphs
        do {
            let resources = try #require(first)
            #expect(resources.id != second.id)
            #expect(resources.matches.pointee.capacity >= 256)
            #expect(resources.grayscale.pixelPlane.count == 64 && resources.color.pixelPlane.count == 256 && resources.glyphs.capacity >= 256)
            resources.matches.pointee.publish(.init(scalar: 97, style: 0, presentation: 0), index: 3)
            #expect(second.matches.pointee.lookup(.init(scalar: 97, style: 0, presentation: 0)) == -2)
        }
        first = nil
        #expect(plane == nil && cache == nil)
    }

    @MainActor @Test func registryPublishesCompleteFacesAndReleasesOnlyTheFinalLease() throws {
        var failNext = true
        let registry = FontGridRegistry {
            if failNext { failNext = false; return nil }
            return FontRasterResources()
        }
        let size = RasterFontSize(points: 13, xdpi: 144, ydpi: 144)
        #expect(registry.acquire(FontGridPlan(), size: size) == nil && registry.count == 0)
        let handle = try #require(TerminalRuntime.ConfigHandle.load(data: Data("font-family = Menlo\nfont-codepoint-map = U+0042=Helvetica".utf8),
                                                           source: URL(fileURLWithPath: "/tmp/font-leases")))
        let plan = try #require(handle.storage.allocation.fontPlan)
        #expect(registry.acquire(plan, size: size) == nil && registry.count == 0)
        weak var released: RenderFontGrid?
        do {
            let first = try #require(registry.acquire(plan, size: size))
            released = first
            let grid = try #require(registry.acquire(plan, size: size))
            #expect(first === grid && registry.count == 1)
            let faces = grid.faces
            let slot = try #require(UInt16(exactly: faces.index(66, style: .regular, presentation: nil)))
            let mapped = try #require(faces.raster(slot))
            #expect(CTFontCopyFamilyName(mapped.font) as String == "Helvetica")
            #expect(faces.raster(slot) === mapped && grid.metrics.cell_width == grid.cell.width)
            let primary = try #require(faces.raster(0))
            #expect(CTFontGetSize(primary.font) == 26)
        }
        #expect(released == nil && registry.count == 0)
    }

    @Test func equallyRankedFacesKeepTheirHistoricalDiscoveryOrder() {
        var ranks = (0..<28).map { FontCandidateRank(score: UInt32(($0 * 17 % 13) % 3), index: $0) }
        FontCandidateRank.sort(&ranks)
        #expect(ranks.map(\.index) == [11, 24, 2, 20, 19, 15, 6, 7, 14, 9, 10, 5, 18, 22, 23, 1, 27, 8, 12, 13, 0, 16, 17, 4, 3, 21, 25, 26])
    }

    @Test func mappedFontSlotsRetryRegistrationAndRecheckCoverageForEachScalar() {
        let map = FontGridPlan()
        let axis = FontGridPlan.Key.Axis(id: 0x77676874, value: 500)
        func descriptor(_ family: String, axes: [FontGridPlan.Key.Axis] = []) -> FontGridPlan.Key {
            .init(family: Data(family.utf8), style: nil, scalar: 0, size: 0, bold: false, italic: false, monospace: false, axes: axes)
        }
        let known = descriptor("Menlo", axes: [axis])
        map.append(.init(first: 32, last: 126, key: known))
        map.append(.init(first: 95, last: 95, key: descriptor("mistty-missing-test-font")))
        map.append(.init(first: 160, last: 160, key: known))
        var installs = 0
        var misses = 0
        var supported = true
        func resolve(_ scalar: UInt32) -> Int32 {
            map.resolve(scalar, discovered: { font, axes in
                guard let font else { misses += 1; return -1 }
                installs += 1
                #expect((CTFontCopyFamilyName(font) as String) == "Menlo")
                #expect(axes == [axis])
                return installs == 1 ? -1 : 0
            }, supports: { $0 == 0 && supported })
        }
        #expect(resolve(31) == -1)
        #expect(resolve(32) == -1)
        #expect(resolve(32) == 0)
        supported = false
        #expect(resolve(126) == -1)
        supported = true
        #expect(resolve(95) == -1)
        #expect(resolve(95) == -1)
        #expect(resolve(160) == 0)
        #expect(installs == 2)
        #expect(misses == 1)
        let resized = map.forGrid()
        #expect(resized.rules == map.rules)
        #expect(resized.resolve(32, discovered: { _, _ in 17 }, supports: { $0 == 17 }) == 17)
        #expect(resolve(32) == 0)
        #expect(descriptor("é") != descriptor("e\u{301}"))
        #expect(descriptor("Menlo") != known)
    }

    @Test func uninitializedFontPlanReportsFailureBeforeVisiting() {
        let failure = ConfiguredFontFaces.visit(.init(), scalars: [65], style: .regular, presentation: nil) { _, _ in
            Issue.record("A configuration without a font plan visited a face")
        }
        guard case .configuration("OutOfMemory") = failure else {
            Issue.record("Expected a configuration failure")
            return
        }
    }

    @MainActor @Test func configuredQueryCopiesFamiliesAndResolvesSpritesAndMissingScalars() throws {
        let result: [String] = try {
            let bytes = Data("font-family = Menlo\nfont-codepoint-map = U+0042=Helvetica".utf8)
            let handle = try #require(TerminalRuntime.ConfigHandle.load(data: bytes, source: URL(fileURLWithPath: "/tmp/font-query")))
            var entries: [String] = []
            let failure = ConfiguredFontFaces.visit(handle.storage.allocation, scalars: [65, 66, 0x2500, 0x1F600, 0xD800],
                                                    style: .regular, presentation: nil) { _, value in
                switch value {
                case .family(let name): entries.append(name)
                case .sprite: entries.append("sprite")
                case .missing: entries.append("missing")
                }
            }
            #expect(failure == nil)
            return entries
        }()
        #expect(result == ["Menlo", "Helvetica", "sprite", "Apple Color Emoji", "missing"])
    }

    @Test func svgDocumentListAcceptsSeparatedRangesAndRejectsTruncatedRecords() {
        // Version 0, document list at byte 10, with two 12-byte records.
        var bytes: [UInt8] = [0, 0, 0, 0, 0, 10, 0, 0, 0, 0, 0, 2]
        for pair: [UInt8] in [[0, 5, 0, 7], [1, 44, 1, 44]] {
            bytes += pair + Array(repeating: 0, count: 8)
        }
        #expect(CoreTextGlyphColors.svgRanges(Data(bytes) as CFData) == [5...7, 300...300])
        #expect(CoreTextGlyphColors.svgRanges(Data(bytes.dropLast()) as CFData) == nil)
        bytes[5] = 255
        #expect(CoreTextGlyphColors.svgRanges(Data(bytes) as CFData) == nil)
    }

    @Test func coldLookupRetriesMappingBeforeRegularFontsAndAcceptsZero() {
        var attempts = 0
        var styles: [CoreTextFontCollection.Style] = []
        let result = CoreTextFontCollection.resolveFallback(style: .italic, sprite: nil, presentation: .emoji,
            mapped: { attempts += 1; return attempts == 2 ? 0 : -1 },
            loaded: { style, mode in
                styles.append(style)
                #expect(mode == .emoji)
                return -1
            },
            discover: { Issue.record("discovery preceded the mapped regular face"); return -1 })
        #expect(result == 0)
        #expect(attempts == 2)
        #expect(styles == [.italic])
    }

    @Test func coldLookupTriesSystemBeforeRelaxingExplicitPresentation() {
        var stages: [String] = []
        let result = CoreTextFontCollection.resolveFallback(style: .bold, sprite: nil, presentation: .text,
            mapped: { -1 },
            loaded: { style, mode in
                stages.append("\(style)-\(mode)")
                return mode == .any ? 8 : -1
            },
            discover: { stages.append("discover"); return -1 })
        #expect(result == 8)
        #expect(stages == ["bold-text", "regular-text", "discover", "regular-any"])
    }

    @Test func coldLookupPrefersMappingThenSpriteOverLoadedFaces() {
        for mapped: Int32 in [-1, 0, 65_535] {
            let result = CoreTextFontCollection.resolveFallback(style: .regular, sprite: 65_528, presentation: .defaultEmoji,
                mapped: { mapped },
                loaded: { _, _ in Issue.record("loaded face preceded a mapped or sprite face"); return -1 },
                discover: { Issue.record("unexpected system discovery"); return -1 })
            #expect(result == (mapped >= 0 ? mapped : 65_528))
        }
    }

    @MainActor @Test func unavailableExplicitFontStyleFallsBackToFamilyDefault() throws {
        let bytes = Data("font-family = Monaco\nfont-style = Medium\n".utf8)
        let handle = try #require(TerminalRuntime.ConfigHandle.load(data: bytes, source: URL(fileURLWithPath: "/tmp/font-style-fallback")))
        var families: [String] = []
        let failure = ConfiguredFontFaces.visit(handle.storage.allocation, scalars: [65], style: .regular, presentation: nil) { _, value in
            if case .family(let name) = value { families.append(name) }
        }
        #expect(failure == nil)
        #expect(families == ["Monaco"])
    }

}
