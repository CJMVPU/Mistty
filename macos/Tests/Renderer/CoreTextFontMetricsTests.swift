import CoreText
import Foundation
import GhosttyKit
import Testing
@testable import Ghostty

struct CoreTextFontMetricsTests {
    @Test func configurationKeepsMetricApplicationOrderAcrossTableGrowth() {
        func order(_ mask: Int) -> [UInt8] {
            let settings = (0..<13).map { index -> ghostty_config_metric_s in
                .init(value: Double(index), kind: mask & (1 << index) == 0 ? GHOSTTY_METRIC_UNSET : GHOSTTY_METRIC_PIXELS)
            }
            return ConfigurationFontPlan.orderedMetrics(settings).map(\.field)
        }
        #expect(order(0) == [])
        #expect(order(0b1010) == [1, 3])
        #expect(order(127) == [2, 6, 0, 4, 1, 5, 3])
        #expect(order(4095) == [2, 6, 8, 9, 0, 10, 4, 11, 7, 1, 5, 3])
        #expect(order(8191) == [6, 0, 10, 12, 4, 1, 5, 3, 2, 9, 11, 7, 8])
    }

    @Test func verticalMetricsHonorTypoSelectionAndFallbackOrder() {
        typealias Table = CoreTextFontMetrics.Table
        let font = CTFontCreateWithName("Menlo" as CFString, 12, nil)
        var os2 = [UInt8](repeating: 0, count: 96)
        os2[1] = 4
        os2[63] = 0x80
        os2[69] = 75
        os2[70] = 0xFF
        os2[71] = 0xEC
        os2[73] = 4
        os2[75] = 120
        os2[77] = 34
        var hhea = [UInt8](repeating: 0, count: 36)
        hhea[5] = 80
        hhea[6] = 0xFF
        hhea[7] = 0xE7
        hhea[9] = 9

        func measure() -> [Double] {
            let value = CoreTextFontMetrics.vertical(font, Table(Data(hhea) as CFData, minimum: 36), Table.os2(Data(os2) as CFData), 0.5)
            return [value.0, value.1, value.2]
        }

        #expect(measure() == [37.5, -10, 2])
        os2[63] = 0
        #expect(measure() == [40, -12.5, 4.5])
        hhea = Array(repeating: 0, count: 36)
        #expect(measure() == [37.5, -10, 2])
        os2[68...71] = [0, 0, 0, 0]
        #expect(measure() == [60, -17, 0])
        #expect(Table.os2(Data(os2.dropLast()) as CFData) == nil)
        os2[1] = 6
        #expect(Table.os2(Data(os2) as CFData) == nil)
        hhea.removeLast()
        let expected: [Double] = [Double(CTFontGetAscent(font)), -Double(CTFontGetDescent(font)), Double(CTFontGetLeading(font))]
        #expect(measure() == expected)
    }
}
