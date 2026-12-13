// One gesture accumulator per pane. Precise devices report pixels, while
// discrete devices report wheel ticks that may be fractional on macOS.
nonisolated struct TerminalWheel {
    struct Settings {
        let width, height: Double
        let preciseMultiplier, discreteMultiplier: Double
        let reportsMouse, alternateScroll, applicationKeys, smooth: Bool
    }

    protocol Target {
        var settings: Settings { get }
        func clearSelection() -> Bool
        func send(key: StaticString, count: UInt)
        func report(button: TerminalMouseButton, count: UInt) -> Bool
        func viewport() -> (position: Double, last: Double)
        func scroll(by rows: Int, animate: Bool)
        func scroll(to row: UInt, position: Double)
    }

    private var pendingX = 0.0
    private var pendingY = 0.0

    /// Returns true when the viewport needs a new frame.
    mutating func scroll<T: Target>(x: Double, y: Double, precise: Bool, target: T) -> Bool {
        let settings = target.settings
        guard x.isFinite, y.isFinite, settings.width > 0, settings.height > 0 else { return false }
        let verticalPixels = precise ? y * settings.preciseMultiplier
            : (y < 0 ? -max(1, -y) : max(1, y)) * settings.height * settings.discreteMultiplier
        let vertical = y == 0 ? 0 : Self.ticks(pixels: verticalPixels, cell: settings.height, pending: &pendingY)
        let horizontal = precise
            ? (x == 0 ? 0 : Self.ticks(pixels: x, cell: settings.width, pending: &pendingX))
            : Self.discreteHorizontal(x)

        if settings.reportsMouse {
            guard target.clearSelection() else { return false }
            if vertical != 0, !target.report(button: vertical > 0 ? .four : .five, count: vertical.magnitude) { return false }
            if horizontal != 0 { _ = target.report(button: horizontal > 0 ? .six : .seven, count: horizontal.magnitude) }
            return false
        }
        if settings.alternateScroll {
            if vertical != 0, target.clearSelection() {
                let key: StaticString = settings.applicationKeys
                    ? (vertical > 0 ? "\u{1b}OA" : "\u{1b}OB")
                    : (vertical > 0 ? "\u{1b}[A" : "\u{1b}[B")
                target.send(key: key, count: vertical.magnitude)
            }
            return false
        }
        if settings.smooth, precise, y != 0 {
            let (current, last) = target.viewport()
            let position = min(max(current - verticalPixels / settings.height, 0), last)
            // Load the incoming edge row before the compositor exposes it.
            let anchor = position.rounded(position > current ? .up : .down)
            guard let row = UInt(exactly: anchor) else { return false }
            target.scroll(to: row, position: position)
            pendingY = 0
        } else if vertical != 0 {
            target.scroll(by: -vertical, animate: settings.smooth)
        }
        return true
    }

    private static func discreteHorizontal(_ offset: Double) -> Int {
        guard let count = Int(exactly: offset.rounded()), count != .min else { return 0 }
        return count
    }

    private static func ticks(pixels: Double, cell: Double, pending: inout Double) -> Int {
        let offset = pending + pixels
        guard abs(offset) >= cell else {
            pending = offset
            return 0
        }
        let integral = (offset / cell).rounded(.towardZero)
        guard let count = Int(exactly: integral), count != .min else { return 0 }
        pending = offset - integral * cell
        return count
    }
}
