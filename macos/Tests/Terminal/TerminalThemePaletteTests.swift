import Testing
@testable import Ghostty

struct TerminalThemePaletteTests {
    @Test func labCoordinatesMatchReferenceColors() {
        // Packed terminal RGB stores red in the low byte.
        let colors: [(UInt32, SIMD3<Float>)] = [
            (0xffffff, SIMD3(100, 0, 0)), (0, .zero), (0x0000ff, SIMD3(53.23, 80.11, 67.22)),
            (0x008000, SIMD3(46.23, -51.70, 49.90)), (0xff0000, SIMD3(32.30, 79.20, -107.86))
        ]
        for (rgb, expected) in colors {
            let lab = TerminalThemePalette.lab(rgb)
            for axis in 0..<3 { #expect(abs(lab[axis] - expected[axis]) < 0.5) }
        }
    }

    @Test func convertingThroughLabRecoversRGB() {
        for rgb: UInt32 in [0xffffff, 0, 0x0000ff, 0x008000, 0xff0000, 0x808080, 0xd0e040] {
            #expect(TerminalThemePalette.rgb(TerminalThemePalette.lab(rgb)) == rgb)
        }
    }
}
