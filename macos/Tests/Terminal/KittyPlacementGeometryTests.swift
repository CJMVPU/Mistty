import GhosttyKit
import Testing
@testable import Ghostty

struct KittyPlacementGeometryTests {
    private func layout(
        image: KittyExtent, cell: KittyExtent, source: KittyPixelRect = .init(),
        offset: KittyPixelOffset = .init(), grid: KittyCellGrid = .init()
    ) -> KittyPlacementLayout {
        KittyPlacementGeometry.layout(.init(source: source, offset: offset, grid: grid), image: image, cell: cell)
    }

    @Test func offsetsInsetTheExplicitDestination() {
        let result = layout(image: .init(width: 4, height: 3), cell: .init(width: 10, height: 20),
                            offset: .init(x: 3, y: 4), grid: .init(cols: 2, rows: 1))
        #expect(result.pixels.width == 17)
        #expect(result.pixels.height == 16)
        #expect(result.grid.cols == 2)
        #expect(result.grid.rows == 1)
    }

    @Test func offsetsClampToTheLastPixelOfTheCell() {
        let cell = KittyExtent(width: 10, height: 20)
        let offset = KittyPixelOffset(x: .max, y: .max)
        let grid = KittyCellGrid(cols: 1, rows: 1)
        let inset = layout(image: .init(), cell: cell, offset: offset, grid: grid).offset
        #expect(inset.x == 9)
        #expect(inset.y == 19)

        let pixels = layout(image: .init(width: 1, height: 1), cell: cell, offset: offset, grid: grid).pixels
        #expect(pixels.width == 1)
        #expect(pixels.height == 1)
    }

    @Test func oneExplicitDimensionPreservesTheImageAspectRatio() {
        let image = KittyExtent(width: 16, height: 9)
        let cell = KittyExtent(width: 10, height: 20)
        let byColumns = layout(image: image, cell: cell, grid: .init(cols: 10, rows: 0)).pixels
        #expect(byColumns.width == 100)
        #expect(byColumns.height == 56)

        let byRows = layout(image: image, cell: cell, grid: .init(cols: 0, rows: 5)).pixels
        #expect(byRows.width == 178)
        #expect(byRows.height == 100)
    }

    @Test func implicitSourceSizeUsesTheRemainingPixels() {
        let result = layout(image: .init(width: 4, height: 3), cell: .init(),
                            source: .init(x: 3, y: 1, width: 0, height: 0))
        #expect(result.pixels.width == 1)
        #expect(result.pixels.height == 2)
    }

    @Test func clippedExplicitSourceDeterminesTheAspectRatio() {
        let result = layout(image: .init(width: 10, height: 10), cell: .init(width: 10, height: 10),
                            source: .init(x: 8, y: 7, width: 8, height: 8), grid: .init(cols: 2, rows: 0))
        #expect(result.pixels.width == 20)
        #expect(result.pixels.height == 30)
    }

    @Test func oversizedExplicitAndDerivedDimensionsSaturate() {
        let image = KittyExtent(width: 1, height: 1)
        let cell = KittyExtent(width: UInt32.max / 2, height: UInt32.max / 2)
        let sizes = [
            layout(image: image, cell: cell, grid: .init(cols: 3, rows: 3)),
            layout(image: image, cell: cell, source: .init(x: 0, y: 0, width: 0, height: .max), grid: .init(cols: 3, rows: 0)),
            layout(image: image, cell: cell, source: .init(x: 0, y: 0, width: .max, height: 0), grid: .init(cols: 0, rows: 3))
        ]
        for result in sizes {
            #expect(result.pixels.width == UInt32.max)
            #expect(result.pixels.height == UInt32.max)
        }
    }

    @Test func clampedOffsetsDoNotExpandTheGrid() {
        let result = layout(image: .init(width: 1, height: 1), cell: .init(width: 1, height: 1),
                            offset: .init(x: .max, y: .max))
        #expect(result.grid.cols == 1)
        #expect(result.grid.rows == 1)
    }

    @Test func missingCellDimensionsLeaveTheGridEmpty() {
        let result = layout(image: .init(width: 1, height: 1), cell: .init(), grid: .init(cols: 1, rows: 0))
        #expect(result.grid.cols == 0)
        #expect(result.grid.rows == 0)
    }
}
