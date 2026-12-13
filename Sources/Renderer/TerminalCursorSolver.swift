// Cursor position and glyph shape have separate clocks. Only submitted frames
// contribute to the trail, so a delayed presentation can reconnect to the last visible body.
nonisolated struct TerminalCursorSolver {
    typealias Point = SIMD2<Float>
    enum Shape: UInt8 { case block, bar, underline }
    enum Mode: UInt8 { case responsive, instant }

    struct Sample {
        var center: Point
        var size: Point
        var roundness: Float = 0
        var blockMix: Float = 1
        var trail = TerminalCursorTrail.Segments()
    }

    static let recoveryDuration: Float = 0.080
    static let minimumDuration: Float = 0.024
    static let maximumDuration: Float = 0.160
    private static let attack: Float = 0.024
    private static let burstHold: Float = 0.120
    private static let geometryDuration: Float = 0.100
    private static let accelerationTime: Float = 0.300

    var mode: Mode = .responsive
    private(set) var initialized = false
    private(set) var running = false
    private var hidden = false
    private var origin = Point.zero
    private(set) var history = TerminalCursorTrail()
    private(set) var velocityFrom = Point.zero
    private(set) var target = Point.zero
    private(set) var size = Point.zero
    private var sizeFrom = Point.zero
    private var blockFrom: Float = 1
    private var geometryBegan: Double = 0
    private(set) var shape: Shape = .block
    private(set) var began: Double = 0
    private(set) var duration: Float = 0
    private(set) var lastTargetAt: Double?
    private var repeatTime: Float = 0
    private(set) var speedMultiplier: Float = 1
    private var shapeFrom: Float = 0
    private var shapeBegan: Double = 0
    private(set) var holdUntil: Double = 0

    init(mode: Mode = .responsive) { self.mode = mode }

    var lastSubmittedTime: Double? { history.lastTime }

    static func length(_ vector: Point) -> Float {
        (vector.x * vector.x + vector.y * vector.y).squareRoot()
    }

    private static func unit(_ value: Float) -> Float { min(max(value, 0), 1) }

    static func progress(_ value: Float) -> Float {
        let remaining = 1 - unit(value)
        return 1 - remaining * remaining * remaining
    }

    static func timing(_ delta: Point, _ width: Float, mode: Mode = .responsive) -> Float {
        if mode == .instant { return 0 }
        let distance = length(delta) / max(width, 1)
        let x = unit((distance - 1) / 7)
        return minimumDuration + (maximumDuration - minimumDuration) * x * x * (3 - 2 * x)
    }

    func velocity(_ now: Double) -> Point {
        guard running && duration > 0 && now < began + Double(duration) else { return .zero }
        let t = Self.unit(Float(now - began) / duration)
        return (target - origin) * (6 * t * (1 - t) / duration) + velocityFrom * ((1 - t) * (1 - 3 * t))
    }

    private static func boundedVelocity(_ incoming: Point, delta: Point, duration: Float) -> Point {
        var result = Point.zero
        for axis in 0..<2 where abs(delta[axis]) >= 0.001 && incoming[axis] * delta[axis] > 0 {
            // Clamp each tangent independently so that a turn keeps velocity on its continuing axis.
            let speed = min(abs(incoming[axis]), 3 * abs(delta[axis]) / duration)
            result[axis] = delta[axis] < 0 ? -speed : speed
        }
        return result
    }

    private mutating func acceleratedDuration(_ base: Float, now: Double) -> Float {
        guard mode != .instant else { return 0 }
        if let lastTargetAt, (0...0.120).contains(now - lastTargetAt) {
            repeatTime = min(Self.accelerationTime, repeatTime + Float(now - lastTargetAt))
        } else {
            repeatTime = 0
        }
        lastTargetAt = now
        let t = repeatTime / Self.accelerationTime
        speedMultiplier = 1 + 1.5 * t * t * (3 - 2 * t)
        return max(Self.minimumDuration, base / speedMultiplier)
    }

    private func amount(_ now: Double) -> Float {
        guard running else { return 0 }
        if now <= holdUntil {
            let elapsed = Float(max(0, now - shapeBegan))
            return shapeFrom + (1 - shapeFrom) * Self.progress(elapsed / Self.attack)
        }
        let t = Self.unit(Float(now - holdUntil) / Self.recoveryDuration)
        return 1 - t * t * (3 - 2 * t)
    }

    private func geometryProgress(_ now: Double) -> Float {
        let t = Self.unit(Float(now - geometryBegan) / Self.geometryDuration)
        return t * t * (3 - 2 * t)
    }

    private func nativeSize(_ now: Double) -> Point {
        let t = geometryProgress(now)
        return t >= 1 ? size : sizeFrom + (size - sizeFrom) * t
    }

    private func blockMix(_ now: Double) -> Float {
        let destination: Float = shape == .block ? 1 : 0
        return blockFrom + (destination - blockFrom) * geometryProgress(now)
    }

    private func body(_ now: Double) -> Sample {
        var pose = Sample(center: target, size: nativeSize(now), blockMix: blockMix(now))
        guard running && now < holdUntil + Double(Self.recoveryDuration) else { return pose }
        let t = duration > 0 ? Self.unit(Float(max(0, now - began)) / duration) : 1
        let deform = amount(now)
        if mode != .instant {
            let travel = t * t * (3 - 2 * t)
            let tangent = duration * t * (1 - t) * (1 - t)
            pose.center = origin + (target - origin) * travel + velocityFrom * tangent
        }
        pose.size *= 1 + 0.12 * deform
        pose.roundness = deform
        return pose
    }

    func sample(_ now: Double) -> Sample {
        var pose = body(now)
        pose.trail = history.segments(at: now, center: pose.center, instant: mode == .instant, began: began)
        return pose
    }

    mutating func recordFrame(_ now: Double, center: Point) {
        guard initialized && !hidden else { return }
        if let last = history.lastTime, now <= last { return }
        if running, center == target, let prior = history.lastCenter, prior != target {
            holdUntil = max(holdUntil, now + Double(TerminalCursorTrail.duration))
        }
        history.record(now, center: center)
    }

    mutating func reset() { self = Self(mode: mode) }

    mutating func hide() { hidden = true }

    private mutating func retarget(_ position: Point, timingWidth: Float, now: Double) {
        let displayed = body(now)
        let delta = position - displayed.center
        let base = max(Self.timing(position - target, timingWidth, mode: mode), Self.timing(delta, timingWidth, mode: mode))
        let segmentDuration = acceleratedDuration(base, now: now)
        let inFlight = running && now < began + Double(duration)
        let incoming = velocity(now)
        if !running || now > holdUntil {
            shapeFrom = displayed.roundness
            shapeBegan = now
        }
        origin = displayed.center
        if mode == .instant {
            velocityFrom = .zero
        } else if inFlight {
            velocityFrom = Self.boundedVelocity(incoming, delta: delta, duration: segmentDuration)
        } else {
            let weight = Self.unit((base - Self.minimumDuration) / (Self.maximumDuration - Self.minimumDuration))
            velocityFrom = delta * (3 * (1 - weight) / segmentDuration)
        }
        target = position
        began = now
        duration = segmentDuration
        holdUntil = now + Double(max(duration + TerminalCursorTrail.duration, Self.burstHold))
        running = true
    }

    mutating func update(target position: Point, size newSize: Point, timingWidth: Float, now: Double, shape newShape: Shape) -> Sample {
        hidden = false
        if !initialized {
            initialized = true
            origin = position
            target = position
            size = newSize
            sizeFrom = newSize
            shape = newShape
            blockFrom = newShape == .block ? 1 : 0
            return sample(now)
        }
        let geometryChanged = newShape != shape || newSize != size
        if geometryChanged {
            sizeFrom = nativeSize(now)
            blockFrom = blockMix(now)
            size = newSize
            shape = newShape
            geometryBegan = now
        }
        if Self.length(position - target) >= 0.5 { retarget(position, timingWidth: timingWidth, now: now) }
        if geometryChanged {
            if !running || now > holdUntil {
                shapeFrom = amount(now)
                shapeBegan = now
            }
            holdUntil = max(holdUntil, now + Double(Self.geometryDuration))
            running = true
        }
        if now >= holdUntil + Double(Self.recoveryDuration) {
            if let last = history.lastCenter, Self.length(last - position) > 0.001 {
                holdUntil = now + Double(TerminalCursorTrail.duration)
                running = true
            } else {
                running = false
                lastTargetAt = nil
                repeatTime = 0
                speedMultiplier = 1
            }
        }
        return sample(now)
    }

    func effect(_ now: Double) -> Float {
        guard running && !hidden else { return 0 }
        return now <= holdUntil ? 1 : Self.unit(amount(now) / 0.02)
    }
}
