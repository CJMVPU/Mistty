import CoreGraphics
import GhosttyKit
import Testing
@testable import Ghostty

struct TerminalGlyphLayoutTests {
    private var grid: FontCellMetrics {
        var grid = FontCellMetrics()
        grid.cell_width = 10
        grid.cell_height = 22
        grid.face_width = 9.6
        grid.face_height = 21.12
        grid.face_y = 0.2
        grid.icon_height = 21.12
        grid.icon_height_single = 44.48 / 3
        return grid
    }

    private func check(_ actual: CGRect, _ x: Double, _ y: Double, _ width: Double, _ height: Double) {
        #expect(abs(actual.origin.x - x) < 1e-10)
        #expect(abs(actual.origin.y - y) < 1e-10)
        #expect(abs(actual.size.width - width) < 1e-10)
        #expect(abs(actual.size.height - height) < 1e-10)
    }

    @Test func textSymbolEmojiAndPowerlineUseTheirOwnBounds() throws {
        typealias Layout = TerminalGlyphLayout
        #expect(Layout.rule(scalar: 120, source: Layout.Source.text.rawValue) == nil)
        let symbol = try #require(Layout.rule(scalar: 0x25A0, source: Layout.Source.symbol.rawValue))
        let square = CGRect(x: 2.864, y: 5.304, width: 10.272, height: 10.272)
        check(symbol.place(square, in: grid, columns: 1), 0, 5.64, 9.6, 9.6)
        check(symbol.place(square, in: grid, columns: 2), 2.864, 5.304, 10.272, 10.272)
        let emoji = try #require(Layout.rule(scalar: 0x1F978, source: Layout.Source.emoji.rawValue))
        check(emoji.place(CGRect(x: 0.46, y: 1, width: 20, height: 20), in: grid, columns: 2), 0.44, 1.4, 18.72, 18.72)

        let bulb = try #require(Layout.nerdFontRule(0xEA61))
        let bounds = CGRect(x: 3.015625, y: 3.76525, width: 9.015625, height: 13.015625)
        check(bulb.place(bounds, in: grid, columns: 1), 0.8125, 5.950695224719102, 7.2125, 10.4125)
        check(bulb.place(bounds, in: grid, columns: 2), 1.015625, 4.7483690308988775, 9.015625, 13.015625)
        let powerline = try #require(Layout.nerdFontRule(0xE0C0))
        for columns in 1...2 {
            check(powerline.place(bounds, in: grid, columns: columns), 0, 0, Double(columns * 10), 22)
        }
        var wide = grid
        wide.cell_width = 21
        check(powerline.place(bounds, in: wide, columns: 2), 0, 0, 21, 22)
    }

    @Test func allNerdFontRulesPreserveSingleAndDoubleCellGeometry() {
        // Previous rasterizer results for the bundled font at 15.25 pt, 96×120 DPI.
        var metrics = grid
        metrics.cell_width = 15
        metrics.cell_height = 34
        metrics.face_width = 15.249999618530273
        metrics.face_height = 33.5499991607666
        metrics.face_y = -0.6249998092651365
        metrics.icon_height = 33.5499991607666
        metrics.icon_height_single = 23.55277718861898
        let input = CGRect(x: -1.25, y: 3.125, width: 10.25, height: 11.75)
        var count = 0
        var digest: UInt64 = 14695981039346656037
        for scalar in UInt32(0)...0x10FFFF {
            guard let rule = TerminalGlyphLayout.nerdFontRule(scalar) else { continue }
            count += 1
            digest = (digest ^ UInt64(scalar)) &* 1099511628211
            for columns in 1...2 {
                let rect = rule.place(input, in: metrics, columns: columns)
                for value in [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height] {
                    digest = (digest ^ Double(value).bitPattern) &* 1099511628211
                }
            }
        }
        #expect(count == 10_410)
        #expect(digest == 0x0ac410e8062cdbd0)
    }
}
