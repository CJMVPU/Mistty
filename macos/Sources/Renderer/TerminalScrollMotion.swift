/// Sub-cell scroll geometry uses the last submitted position and presentation time.
/// The four regions cover independent splits. Overlapping operations invalidate
/// the frozen scene, because their source pixels no longer have a unique mapping.
nonisolated extension ScrollRect {
    func matches(_ r: Self) -> Bool { left == r.left && right == r.right && top == r.top && bottom == r.bottom }
    func overlaps(_ r: Self) -> Bool { left < r.right && r.left < right && top < r.bottom && r.top < bottom }
}

nonisolated extension ScrollRegion {
    static let duration = 0.100

    private func progress(at time: Double) -> Float { Float(max(0, min(1, (time - began) / Self.duration))) }

    func speed(at time: Double) -> Float {
        let t = progress(at: time)
        return (target - origin) * (6 * t * (1 - t) / Float(Self.duration)) + velocity * ((1 - t) * (1 - 3 * t))
    }

    mutating func sample(at time: Double) {
        guard abs(shown - target) > 0.01 else { shown = target; return }
        let t = progress(at: time)
        shown = origin + (target - origin) * (t * t * (3 - 2 * t)) + velocity * (Float(Self.duration) * t * (1 - t) * (1 - t))
        if abs(shown - target) < 0.01 { shown = target }
    }

    mutating func retarget(_ event: ScrollEvent, input: ScrollInput, sampledAt: Double?) -> Bool {
        let incoming = speed(at: sampledAt ?? input.now)
        start = shown - Float(event.rows) * input.cell_height
        target = input.alternate ? 0 : Float(input.fraction) * input.cell_height
        origin = start
        began = max(input.now, sampledAt ?? input.now)
        let delta = target - origin
        // A monotone Hermite tangent carries speed through a repeated scroll;
        // a reversal drops velocity that would briefly move in the wrong direction.
        let limit = min(abs(incoming), 3 * abs(delta) / Float(Self.duration))
        velocity = incoming * delta > 0 ? (delta < 0 ? -limit : limit) : 0
        shown = start
        if !input.alternate && input.precision {
            shown = target
            origin = target
            velocity = 0
        }
        return abs(shown) < Float(event.rect.bottom - event.rect.top) * input.cell_height
    }
}

private nonisolated struct ScrollChanges {
    var events = InlineArray<4, ScrollEvent>(repeating: .init())
    var count = 0

    mutating func append(_ event: ScrollEvent) -> Bool {
        for i in 0..<count {
            if events[i].rect.matches(event.rect) {
                let (rows, overflow) = events[i].rows.addingReportingOverflow(event.rows)
                guard !overflow else { return false }
                events[i].rows = rows
                return true
            }
            if events[i].rect.overlaps(event.rect) { return false }
        }
        guard count < events.count else { return false }
        events[count] = event
        count += 1
        return true
    }
}

nonisolated extension ScrollMotionState {
    mutating func reset() {
        len = 0
        sampled = false
        animating = false
    }

    private func changes(for input: ScrollInput) -> ScrollChanges? {
        var result = ScrollChanges()
        if !input.alternate {
            guard input.viewport_serial != viewport_serial else { return input.viewport == viewport ? result : nil }
            guard input.animate else { return nil }
            let delta = input.viewport - viewport
            guard delta.magnitude < Int(input.rows) else { return nil }
            let rect = ScrollRect(left: 0, top: 0, right: input.cols, bottom: input.rows)
            result.events[0] = .init(rect: rect, rows: Int32(-delta))
            result.count = 1
        } else if serial < input.serial {
            guard input.serial - serial <= input.capacity else { return nil }
            for cursor in serial..<input.serial {
                let event = input.events[Int(cursor % UInt64(input.capacity))]
                guard result.append(event) else { return nil }
            }
        }
        return result
    }

    mutating func update(_ input: ScrollInput) -> Bool {
        let valid = input.enabled && initialized && epoch == input.epoch && rows == input.rows &&
            cols == input.cols && alternate == input.alternate
        defer {
            initialized = true
            serial = input.serial
            epoch = input.epoch
            viewport_serial = input.viewport_serial
            viewport = input.viewport
            rows = input.rows
            cols = input.cols
            alternate = input.alternate
        }
        guard valid, let changes = changes(for: input) else { reset(); return false }
        guard changes.count > 0 else { return false }
        let stamp = sampled ? sampled_at : nil
        var count = len
        var moving = false
        let accepted = withUnsafeMutableBytes(of: &regions) { raw in
            let regions = raw.bindMemory(to: ScrollRegion.self)
            for index in 0..<count { regions[index].start = regions[index].shown }
            for i in 0..<changes.count {
                let event = changes.events[i]
                guard event.rows.magnitude < Int(event.rect.bottom - event.rect.top) else { return false }
                var index = 0
                while index < count && !regions[index].rect.matches(event.rect) {
                    if regions[index].rect.overlaps(event.rect) { return false }
                    index += 1
                }
                if index == count {
                    guard count < regions.count else { return false }
                    regions[index] = ScrollRegion()
                    regions[index].rect = event.rect
                    regions[index].began = max(input.now, stamp ?? input.now)
                    count += 1
                }
                guard regions[index].retarget(event, input: input, sampledAt: stamp) else { return false }
            }
            moving = regions.prefix(count).contains { abs($0.shown - $0.target) > 0.01 }
            return true
        }
        guard accepted else { reset(); return false }
        len = count
        animating = moving
        return true
    }

    /// A snapshot borrows the current pose. Only an actual window frame samples
    /// the curve and advances the monotonic presentation clock.
    mutating func present(at time: Double?, rects: UnsafeMutablePointer<Float>?, offsets: UnsafeMutablePointer<Float>?,
                          cell: SIMD2<Float>, padding: SIMD2<Float>) {
        let stamp = time.map { max($0, sampled ? sampled_at : $0) }
        var count = len
        var moving = false
        withUnsafeMutableBytes(of: &regions) { raw in
            let regions = raw.bindMemory(to: ScrollRegion.self)
            if let stamp {
                // Sample before compacting so a moved last element has its new pose.
                for i in 0..<count { regions[i].sample(at: stamp) }
                var i = 0
                while i < count {
                    if regions[i].shown == 0 && regions[i].target == 0 {
                        count -= 1
                        regions[i] = regions[count]
                    } else { i += 1 }
                }
            }
            for i in 0..<count {
                let r = regions[i]
                moving = moving || abs(r.shown - r.target) > 0.01
                rects?[4 * i] = padding.x + Float(r.rect.left) * cell.x
                rects?[4 * i + 1] = padding.y + Float(r.rect.top) * cell.y
                rects?[4 * i + 2] = padding.x + Float(r.rect.right) * cell.x
                rects?[4 * i + 3] = padding.y + Float(r.rect.bottom) * cell.y
                offsets?[2 * i] = r.shown
                offsets?[2 * i + 1] = r.start
            }
        }
        len = count
        animating = moving
        if let stamp {
            sampled = true
            sampled_at = stamp
        }
    }
}

nonisolated extension ScrollHitFrame {
    /// Translate a hit on the last submitted frame back to live terminal cells.
    /// An outgoing row in the alternate screen cannot be selected after it has scrolled away.
    func terminalY(atX x: Double, y: Double, journal: ScrollHitJournal?) -> Double? {
        let unmapped: Double? = withUnsafeBytes(of: rects) { rectBytes in
            withUnsafeBytes(of: offsets) { offsetBytes in
                let boxes = rectBytes.bindMemory(to: Float.self)
                let shifts = offsetBytes.bindMemory(to: Float.self)
                for i in 0..<Int(count) {
                    let left = Double(boxes[4 * i]), top = Double(boxes[4 * i + 1])
                    let right = Double(boxes[4 * i + 2]), bottom = Double(boxes[4 * i + 3])
                    if x >= left && x < right && y >= top && y < bottom {
                        let result = y - Double(shifts[2 * i])
                        return alternate && (result < top || result >= bottom) ? nil : result
                    }
                }
                return y
            }
        }
        guard var result = unmapped else { return nil }
        guard alternate, let journal else { return result }
        guard epoch == journal.epoch else { return nil }
        guard serial < journal.serial else { return result }
        guard journal.serial - serial <= journal.capacity else { return nil }
        let column = (x - journal.left) / journal.cell_width
        for cursor in serial..<journal.serial {
            let event = journal.events[Int(cursor % UInt64(journal.capacity))]
            let r = event.rect
            let row = (result - journal.top) / journal.cell_height
            if column >= Double(r.left) && column < Double(r.right) && row >= Double(r.top) && row < Double(r.bottom) {
                let moved = row + Double(event.rows)
                guard moved >= Double(r.top), moved < Double(r.bottom) else { return nil }
                result += Double(event.rows) * journal.cell_height
            }
        }
        return result
    }
}
