import GhosttyKit
import Testing
@testable import Ghostty

struct TerminalCursorAppearanceTests {
    // FNV-1a over explicitly ordered bytes from the pre-migration renderer.
    private struct Fingerprint {
        var value: UInt64 = 14_695_981_039_346_656_037

        mutating func append<T: FixedWidthInteger>(_ field: T) {
            withUnsafeBytes(of: field.littleEndian) { bytes in
                for byte in bytes {
                    value = (value ^ UInt64(byte)) &* 1_099_511_628_211
                }
            }
        }
    }

    @Test func visibilityAndBlinkAcrossAllTerminalStyles() {
        var fingerprint = Fingerprint()
        for style in UInt8(0)...3 {
            for mask in 0..<128 {
                func flag(_ bit: Int) -> Bool { mask & (1 << bit) != 0 }
                let decision = CursorVisibility(style: style, in_viewport: flag(0), preedit: flag(1),
                                                password: flag(2), visible: flag(3), focused: flag(4),
                                                blinking: flag(5), blink_phase: flag(6)).decision
                fingerprint.append(decision.style)
                fingerprint.append(UInt8(decision.needs_blink ? 1 : 0))
            }
        }
        #expect(fingerprint.value == 0x1b1e_3cba_3f0e_1725)
    }

    private var paint: CursorPaint {
        .init(defaults: .init(foreground: 0x332211, background: 0x665544),
              cell: .init(foreground: 0xa99271, background: 0x2f9fc1),
              color: TerminalRowPaint.cellForeground, text: TerminalRowPaint.cellBackground,
              override_color: TerminalRowPaint.defaultColor, opacity: 0.5, column: 3,
              focused: true, inverse: false, wide_cell: false, spacer_tail: false, viewport_tail: false)
    }

    @Test func blackOSCOverrideAndInvertedTextAreIndependent() {
        var input = paint
        input.inverse = true
        #expect(input.overlay.glyph_color == 0x802f9fc1)
        #expect(input.overlay.text_color == 0xffa99271)
        input.override_color = 0
        #expect(input.overlay.glyph_color == 0x80000000)
        #expect(input.overlay.text_color == 0xffa99271)
        input.opacity = 0
        #expect(input.overlay.glyph_color == 0)
        input.focused = false
        #expect(input.overlay.glyph_color == 0xff000000)
    }

    @Test func glyphAndTextFollowTheirRespectiveWideCellTail() {
        var input = paint
        input.viewport_tail = true
        #expect(input.overlay.glyph_width == 2)
        #expect(input.overlay.glyph_column == 2)
        #expect(input.overlay.text_column == 3)
        #expect(!input.overlay.wide_text)
        input.viewport_tail = false
        input.spacer_tail = true
        #expect(input.overlay.glyph_width == 1)
        #expect(input.overlay.glyph_column == 3)
        #expect(input.overlay.text_column == 2)
        #expect(input.overlay.wide_text)
        input.column = 0
        input.viewport_tail = true
        #expect(input.overlay.glyph_column == 0)
        #expect(input.overlay.text_column == 0)
    }

    @Test func blockGlyphAndTextMatchFrozenRendererAcrossPaintOptions() {
        let body = [TerminalRowPaint.defaultColor, 0xa19371, TerminalRowPaint.cellForeground, TerminalRowPaint.cellBackground]
        let text = [TerminalRowPaint.defaultColor, 0x126a9b, TerminalRowPaint.cellForeground, TerminalRowPaint.cellBackground]
        let overrides = [TerminalRowPaint.defaultColor, 0, 0x5d3b19]
        let opacities = [0, 0.000001, 1.0 / 255, 0.5, 0.500001, 254.0 / 255, 1]
        var input = paint
        var fingerprint = Fingerprint()
        for inverse in [false, true] {
            input.inverse = inverse
            for color in body {
                input.color = color
                for color in text {
                    input.text = color
                    for override in overrides {
                        input.override_color = override
                        for focused in [false, true] {
                            input.focused = focused
                            for opacity in opacities {
                                input.opacity = opacity
                                appendWidthsAndPositions(input, to: &fingerprint)
                            }
                        }
                    }
                }
            }
        }
        #expect(fingerprint.value == 0xbc8e_a9f9_8176_c9c5)
    }

    private func appendWidthsAndPositions(_ input: CursorPaint, to fingerprint: inout Fingerprint) {
        var input = input
        // A narrow cell and a leading spacer share the same paint flags.
        for (wide, tail) in [(false, false), (false, false), (true, false), (false, true)] {
            input.wide_cell = wide
            input.spacer_tail = tail
            for (column, viewportTail) in [(UInt16(0), false), (3, false), (3, true)] {
                input.column = column
                input.viewport_tail = viewportTail
                let overlay = input.overlay
                fingerprint.append(overlay.glyph_color)
                fingerprint.append(overlay.text_color)
                fingerprint.append(overlay.glyph_column)
                fingerprint.append(overlay.text_column)
                fingerprint.append(overlay.glyph_width)
                fingerprint.append(UInt8(overlay.wide_text ? 1 : 0))
            }
        }
    }
}
