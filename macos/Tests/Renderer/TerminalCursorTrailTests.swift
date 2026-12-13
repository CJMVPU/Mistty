import Testing
@testable import Ghostty

struct TerminalCursorTrailTests {
    @Test func compactKeepsPreviousFrameCornersAndReversals() {
        var path = TerminalCursorTrail.Segments()
        for point: SIMD2<Float> in [[-1, 0], [-2, 0], [-3, 0], [-4, 0], [-4, 1], [-4, 2]] { path.append(point) }
        path.compact()
        #expect(path.count == 3)
        #expect(path[0].lowHalf == [-1, 0])
        #expect(path[1].lowHalf == [-4, 0])
        #expect(path[2].lowHalf == [-4, 2])
        #expect(abs(path[0].z - 0.875) < 0.000001)
        #expect(abs(path[2].z - 0.75) < 0.000001)

        var reversed = TerminalCursorTrail.Segments()
        for point: SIMD2<Float> in [[-1, 0], [-5, 0], [-3, 0]] { reversed.append(point) }
        reversed.compact()
        #expect(reversed.count == 3)
    }

    @Test func taperIsIndependentOfStraightPathSampleCount() {
        var low = TerminalCursorTrail.Segments(), high = TerminalCursorTrail.Segments()
        for x: Float in [-2, -10] { low.append([x, 0]) }
        for x: Float in [-2, -3, -4, -8, -10] { high.append([x, 0]) }
        low.compact()
        high.compact()
        #expect(low.count == high.count)
        for i in 0..<low.count { #expect(low[i] == high[i]) }
    }

    @Test func samplingLeavesTheLastSubmissionAndBoundedHistoryIntact() {
        var history = TerminalCursorTrail()
        for index in 0..<40 {
            history.record(Double(index) / 2000, center: [Float(index), Float(index % 2)])
        }
        #expect(history.count == 32)
        let time = Double(39) / 2000
        for index in 0..<3 {
            let segments = history.segments(at: 0.02, center: [40, Float(index)], instant: index == 1, began: time)
            #expect(segments.count > 0)
            #expect(history.lastTime == time)
            #expect(history.lastCenter == [39, 1])
        }
        history.record(1, center: [40, 0])
        history.record(1.01, center: [40, 0])
        history.record(1.02, center: [40, 0])
        #expect(history.count == 3)
        #expect(history.lastTime == 1.02)
        #expect(history.segments(at: 2, center: [40, 0], instant: true, began: 1).count == 0)
    }
}
