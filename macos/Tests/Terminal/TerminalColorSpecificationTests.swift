import Testing
@testable import Ghostty

struct TerminalColorSpecificationTests {
    private func fraction(_ source: String) -> Double? {
        var text = source
        return text.withUTF8 { TerminalColorSpecification.fraction($0[...]) }
    }

    @Test func listedNamesResolveToTheirPublishedRGBValues() throws {
        let listing = try #require(TerminalNamedColors.listing.withUTF8Buffer { String(validating: $0, as: UTF8.self) })
        let lines = listing.split(separator: "\n")
        #expect(lines.count == 782)
        for line in lines {
            let pair = line.split(separator: " = #")
            #expect(pair.count == 2)
            let name = try #require(pair.first)
            let hex = try #require(pair.last)
            let rgb = try #require(UInt32(hex, radix: 16))
            #expect(TerminalColorSpecification.explicitRGB(String(name)) == rgb)
            #expect(TerminalColorSpecification.explicitRGB(name.uppercased()) == rgb)
        }
        #expect(TerminalColorSpecification.explicitRGB(" FoReStGrEeN\t") == 0x228b22)
        #expect(TerminalColorSpecification.explicitRGB("ſnow") == nil)
        #expect(TerminalColorSpecification.explicitRGB("red\0") == nil)
    }

    @Test func decimalIntensityPreservesPrecisionAndSigns() {
        let samples: [(String, Double)] = [
            ("0", 0), ("1", 1), ("0.5", 0.5), ("0.25", 0.25), ("1.0", 1), ("1.000000", 1), ("0.0", 0),
            (".5", 0.5), ("1.", 1), ("00.00", 0), ("+0.5", 0.5), ("-0", 0), ("-0.000", 0),
            ("0.3", 0.3), ("0.123456789012345", 0.123456789012345)
        ]
        for (text, value) in samples { #expect(fraction(text) == value) }
        #expect(fraction("-0")?.sign == .minus)
        #expect(fraction("0." + String(repeating: "3", count: 400)) == fraction("0.333333333333333"))
    }

    @Test func invalidIntensityValidatesEveryDigit() {
        let invalid = [
            "-0.5", "-1", "1.0000001", "2", "255", String(repeating: "1", count: 400),
            "", ".", "+", "-", "+.", "abc", "0.5x", "0x0.8", "0..5", "0.5.5", " 0.5", "0.5 ", "1e-1", "nan", "inf",
            "0." + String(repeating: "3", count: 400) + "x"
        ]
        for text in invalid { #expect(fraction(text) == nil) }
    }
}
