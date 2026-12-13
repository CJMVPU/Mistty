/// Positions actually presented to the GPU. Sampling and retargeting read this
/// value without appending. Only the successful submission records its center.
nonisolated struct TerminalCursorTrail {
    typealias Point = SIMD2<Float>
    static let duration: Float = 0.040
    private struct Entry {
        var time: Double = 0
        var center: Point = .zero
    }

    private var history = InlineArray<32, Entry>(repeating: Entry())
    private var first = 0
    private(set) var count = 0
    var lastTime: Double? { count == 0 ? nil : self[count - 1].time }
    var lastCenter: Point? { count == 0 ? nil : self[count - 1].center }

    private subscript(index: Int) -> Entry { history.span[(first + index) & 31] }

    mutating func record(_ time: Double, center: Point) {
        var entries = history.mutableSpan
        let cutoff = time - Double(Self.duration)
        while count > 1 && entries[(first + 1) & 31].time <= cutoff {
            first = (first + 1) & 31
            count -= 1
        }
        // Keep the first stationary sample as the end of the preceding edge.
        if count >= 2 && entries[(first + count - 1) & 31].center == center && entries[(first + count - 2) & 31].center == center {
            entries[(first + count - 1) & 31].time = time
            return
        }
        if count == 32 {
            first = (first + 1) & 31
            count -= 1
        }
        entries[(first + count) & 31] = Entry(time: time, center: center)
        count += 1
    }

    struct Segments {
        private var points = InlineArray<32, SIMD4<Float>>(repeating: SIMD4(0, 0, 0, 1))
        private(set) var count = 0

        /// Borrow the active prefix once for the complete uniform update.
        func withPoints(_ body: (Span<SIMD4<Float>>) -> Void) { body(points.span.extracting(first: count)) }

        subscript(index: Int) -> SIMD4<Float> { points[index] }

        mutating func append(_ offset: Point, radius: Float = 0, opacity: Float = 1) {
            points[count] = SIMD4(offset.x, offset.y, radius, opacity)
            count += 1
        }

        /// Keep the last submitted body, corners and reversals. The error bound
        /// is 0.001 pixel per removed point, with at most 32 points in the trail.
        mutating func compact() {
            var points = points.mutableSpan
            var kept = 0
            for index in 0..<count {
                let point = points[index].lowHalf
                while kept >= 2 {
                    let a = points[kept - 2].lowHalf, b = points[kept - 1].lowHalf
                    let delta = point - a, squared = (delta * delta).sum()
                    if squared < 0.000001 { break }
                    let t = ((b - a) * delta).sum() / squared
                    if t < 0 || t > 1 || length(b - a - delta * t) > 0.001 { break }
                    kept -= 1
                }
                points[kept] = points[index]
                kept += 1
            }
            count = kept
            var total: Float = 0
            var previous = Point.zero
            for i in 0..<count {
                let point = points[i].lowHalf
                total += length(point - previous)
                points[i].z = total
                previous = point
            }
            for i in 0..<count { points[i].z = 0.9 - 0.15 * points[i].z / max(total, 0.001) }
        }
    }

    func segments(at now: Double, center: Point, instant: Bool, began: Double) -> Segments {
        var result = Segments()
        guard let latest = lastTime else { return result }
        var previous = center, arrival = began
        let cutoff = min(now - Double(Self.duration), latest)
        let entries = history.span
        for i in (0..<count).reversed() {
            let point = entries[(first + i) & 31]
            var position = point.center
            if !instant && point.time < cutoff && i + 1 < count {
                let next = entries[(first + i + 1) & 31]
                let t = Float((cutoff - point.time) / (next.time - point.time))
                position += (next.center - position) * t
            }
            if Self.length(position - previous) > 0.001 {
                if instant {
                    let age = Float(max(0, now - arrival))
                    if age >= Self.duration { break }
                    result.append(position - center, radius: 0.55, opacity: 0.35 * (1 - age / Self.duration))
                } else {
                    result.append(position - center)
                }
                previous = position
            }
            if !instant && point.time <= cutoff { break }
            arrival = point.time
        }
        if !instant { result.compact() }
        return result
    }

    private static func length(_ value: Point) -> Float { (value * value).sum().squareRoot() }
}
