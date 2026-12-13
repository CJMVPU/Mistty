import GhosttyKit
import Testing
@testable import Ghostty

struct KittyPixelTests {
    @Test func convertsDecodedChannelsToRGBA() {
        func convert(_ format: UInt8, _ input: [UInt8], count: Int) -> [UInt8] {
            var result = [UInt8](repeating: 0, count: count * 4)
            result.withUnsafeMutableBytes { output in
                input.withUnsafeBufferPointer { pixels in
                    PixelCompositor.rgba(output: output.baseAddress!, input: pixels.baseAddress!, pixels: count, format: format)
                }
            }
            return result
        }
        #expect(convert(PixelLayout.rgb, [1, 2, 3, 4, 5, 6], count: 2) == [1, 2, 3, 255, 4, 5, 6, 255])
        #expect(convert(PixelLayout.gray, [7, 8], count: 2) == [7, 7, 7, 255, 8, 8, 8, 255])
        #expect(convert(PixelLayout.grayAlpha, [7, 100, 8, 200], count: 2) == [7, 7, 7, 100, 8, 8, 8, 200])
        #expect(convert(PixelLayout.rgba, [1, 2, 3, 4], count: 1) == [1, 2, 3, 4])
    }

    @Test func fillsEveryPixel() {
        var result = [UInt8](repeating: 0, count: 8)
        result.withUnsafeMutableBytes { PixelCompositor.fill($0.baseAddress!, count: $0.count, color: 0x01020304) }
        #expect(result == [1, 2, 3, 4, 1, 2, 3, 4])
        result.withUnsafeMutableBytes { PixelCompositor.fill($0.baseAddress!, count: $0.count, color: 0) }
        #expect(result == Array(repeating: 0, count: 8))
    }

    private func compose(_ base: [UInt8], source: [UInt8], width: UInt32, x: UInt32 = 0, y: UInt32 = 0,
                         overwrite: Bool = false) -> [UInt8] {
        var result = base
        let sourceWidth = UInt32(source.count / 4)
        let rect = KittyBlitRect(dst_stride: width, dst_height: UInt32(base.count) / (width * 4), dst_x: x, dst_y: y,
                                 src_stride: sourceWidth, src_x: 0, src_y: 0, width: sourceWidth, height: 1)
        result.withUnsafeMutableBytes { output in
            source.withUnsafeBytes { PixelCompositor.compose(output: output.baseAddress!, input: $0.baseAddress!, rect: rect, overwrite: overwrite) }
        }
        return result
    }

    @Test func clipsRightEdgeAndOutOfBoundsRowsAndColumns() {
        let canvas = [UInt8](repeating: 0, count: 16)
        #expect(compose(canvas, source: [1, 2, 3, 4, 5, 6, 7, 8], width: 2, x: 1, y: 1, overwrite: true) ==
                Array(repeating: 0, count: 12) + [1, 2, 3, 4])
        let solid = [UInt8](repeating: 9, count: 16)
        #expect(compose(solid, source: [1, 1, 1, 1], width: 2, x: 2, overwrite: true) == solid)
        #expect(compose(solid, source: [1, 1, 1, 1], width: 2, y: 2, overwrite: true) == solid)
    }

    @Test func blendsAlphaAndPreservesHiddenColorAndIntegerRounding() {
        let base: [UInt8] = [10, 20, 30, 40]
        #expect(compose(base, source: [100, 110, 120, 255], width: 1) == [100, 110, 120, 255])
        #expect(compose(base, source: [100, 110, 120, 0], width: 1) == base)
        #expect(compose([0, 0, 0, 255], source: [255, 255, 255, 128], width: 1) == [128, 128, 128, 255])
        #expect(compose([0, 0, 0, 0], source: [200, 100, 50, 128], width: 1) == [200, 100, 50, 128])
        let pixels: [UInt8] = [55, 66, 77, 0, 201, 12, 87, 1, 30, 67, 193, 45, 1, 1, 1, 1]
        let source: [UInt8] = [92, 31, 43, 0, 9, 245, 17, 1, 243, 11, 69, 91, 0, 0, 0, 0]
        #expect(compose(pixels, source: source, width: 4) == [92, 31, 43, 0, 104, 128, 51, 2, 192, 24, 99, 120, 0, 0, 0, 1])
    }
}
