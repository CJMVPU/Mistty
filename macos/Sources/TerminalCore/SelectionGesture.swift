nonisolated struct GestureTime {
    var low: UInt64 = 0
    var high: Int32 = 0
    var present = false
}

nonisolated struct DragPixels {
    var clickX: Double = 0
    var dragX: Double = 0
    var columns: UInt32 = 0
    var cellWidth: UInt32 = 0
    var paddingLeft: UInt32 = 0
    var rectangle = false
}

nonisolated struct GestureInput {
    var pin: UnsafePointer<PagePosition>?
    var time = GestureTime()
    var interval: UInt64 = 0
    var x: Double = 0
    var y: Double = 0
    var distance: Double = 0
    var height: UInt32 = 0
    var behaviors: UInt8 = 0
    var pixels = DragPixels()
}

nonisolated struct GestureState {
    var anchor: UnsafeMutablePointer<PagePosition>?
    var generation = 0
    var time = GestureTime()
    var x: Double = 0
    var y: Double = 0
    var screen: UInt8 = 0
    var count: UInt8 = 0
    var behavior: UInt8 = 0
    var autoscroll: UInt8 = 0
    var dragged = false

    enum Event: UInt8 { case press, drag, tick, release, pressure, reset }
    enum Outcome: UInt8 { case empty, selection, noMemory }
    private enum Behavior: UInt8 { case cell, word, line, output }

    private func owner(in screens: TerminalScreens) -> UnsafeMutableRawPointer? {
        if screen == 0 { return generation == 0 ? screens.primary : nil }
        return generation == screens.alternate_generation ? screens.alternate : nil
    }

    func validAnchor(in screens: TerminalScreens) -> UnsafeMutablePointer<PagePosition>? {
        guard screen == screens.active_key, owner(in: screens) != nil else { return nil }
        return anchor
    }

    private mutating func untrack(_ host: some GestureProvider) {
        if let anchor, let screen = owner(in: host.screens) { host.untrack(screen, anchor) }
        anchor = nil
    }

    private mutating func clear(consumed: Bool) {
        count = 0
        time.present = false
        behavior = Behavior.cell.rawValue
        autoscroll = 0
        dragged = consumed
    }

    private mutating func cancel(_ host: some GestureProvider) {
        clear(consumed: false)
        untrack(host)
    }

    mutating func deepPress(in screens: TerminalScreens, word: (PagePosition) -> GestureRange?,
                            release: (UnsafeMutablePointer<PagePosition>) -> Void) -> GestureRange? {
        guard let pin = validAnchor(in: screens) else { return nil }
        let range = word(pin.pointee)
        clear(consumed: true)
        release(pin)
        anchor = nil
        return range
    }

    mutating func handle(_ kind: Event, input: GestureInput, host: some GestureProvider, result: inout GestureRange) -> Outcome {
        switch kind {
        case .reset:
            cancel(host)
        case .press:
            return press(input, host: host, result: &result)
        case .release:
            if count != 0 {
                if let pin = input.pin, let anchor = validAnchor(in: host.screens) {
                    if !Self.same(pin.pointee, anchor.pointee) { dragged = true }
                } else { dragged = true }
                autoscroll = 0
            }
        case .pressure:
            if let word = deepPress(in: host.screens, word: { host.query(.word, at: $0) },
                                    release: { host.untrack(host.screens.active!, $0) }) { result = word; return .selection }
        case .drag:
            guard count > 0, let anchor = validAnchor(in: host.screens) else { return .empty }
            return drag(input, from: anchor.pointee, to: input.pin!.pointee, host: host, result: &result)
        case .tick:
            guard count > 0, autoscroll != 0 else { return .empty }
            guard validAnchor(in: host.screens) != nil else { cancel(host); return .empty }
            var position = PagePosition()
            guard host.scroll(autoscroll == 1 ? -1 : 1, &position),
                  let anchor = validAnchor(in: host.screens) else { return .empty }
            return drag(input, from: anchor.pointee, to: position, host: host, result: &result)
        }
        return .empty
    }

    private mutating func press(_ input: GestureInput, host: some GestureProvider, result: inout GestureRange) -> Outcome {
        let pressed = input.pin!
        let dx = input.x - x, dy = input.y - y
        // A NaN distance historically does not exceed the configured threshold.
        if count > 0, time.isWithin(input.interval, of: input.time), !((dx * dx + dy * dy).squareRoot() > input.distance),
           validAnchor(in: host.screens) != nil {
            count = min(count + 1, 3)
        } else {
            if count != 0 {
                count = 0
                behavior = Behavior.cell.rawValue
                untrack(host)
            }
            guard let tracked = host.track(pressed) else { return .noMemory }
            anchor = tracked
            screen = host.screens.active_key
            generation = screen == 0 ? 0 : host.screens.alternate_generation
            x = input.x
            y = input.y
            count = 1
        }
        time = input.time
        dragged = false
        autoscroll = 0
        behavior = (input.behaviors >> (2 * (count - 1))) & 3
        let selection: GestureRange?
        switch Behavior(rawValue: behavior)! {
        case .cell: return .empty
        case .word: selection = host.query(.word, at: pressed.pointee)
        case .line: selection = host.query(.line, at: pressed.pointee)
        case .output: selection = host.query(.output, at: pressed.pointee)
        }
        guard let selection else { return .empty }
        result = selection
        return .selection
    }

    private mutating func drag(_ input: GestureInput, from click: PagePosition, to current: PagePosition,
                               host: some GestureProvider, result: inout GestureRange) -> Outcome {
        if !Self.same(click, current) { dragged = true }
        autoscroll = input.y <= 1 ? 1 : input.y > Double(input.height) - 1 ? 2 : 0
        switch Behavior(rawValue: behavior)! {
        case .cell:
            var pixels = input.pixels
            var start = click, end = current
            pixels.clickX = x
            guard pixels.select(start: &start, end: &end, dimensions: host.dimensions) else { return .empty }
            result = GestureRange(start: start, end: end, rectangle: pixels.rectangle)
            dragged = true
        case .word:
            guard let origin = host.query(.between, at: click, toward: current),
                  let point = host.query(.between, at: current, toward: click) else { return .empty }
            result = current.precedes(click) ? .init(start: point.start, end: origin.end, rectangle: false) :
                .init(start: origin.start, end: point.end, rectangle: false)
        case .line:
            guard let point = host.line(at: current), let origin = host.line(at: click) else { return .empty }
            result = origin
            if current.precedes(click) { result.start = point.start } else { result.end = point.end }
        case .output:
            guard let origin = host.query(.output, at: click) else { return .empty }
            result = origin
            if let point = host.query(.output, at: current) {
                if current.precedes(click) { result.start = point.start } else { result.end = point.end }
            }
        }
        return .selection
    }

    private static func same(_ first: PagePosition, _ second: PagePosition) -> Bool {
        first.node == second.node && first.x == second.x && first.y == second.y
    }
}

private nonisolated extension GestureTime {
    var nanoseconds: Int128 { (Int128(high) << 64) | Int128(low) }
    func isWithin(_ interval: UInt64, of next: Self) -> Bool {
        guard present, next.present else { return false }
        let delta = next.nanoseconds - nanoseconds
        return delta >= 0 && UInt64(clamping: delta) <= interval
    }
}

nonisolated enum GestureQuery: UInt8 { case word, between, line, fullLine, output }

nonisolated protocol GestureProvider {
    var screens: TerminalScreens { get }
    var dimensions: Int { get }
    func track(_ pin: UnsafePointer<PagePosition>) -> UnsafeMutablePointer<PagePosition>?
    func untrack(_ screen: UnsafeMutableRawPointer, _ pin: UnsafeMutablePointer<PagePosition>)
    func scroll(_ delta: Int8, _ pin: inout PagePosition) -> Bool
    func query(_ kind: GestureQuery, at pin: PagePosition, toward: PagePosition?) -> GestureRange?
}

nonisolated extension GestureProvider {
    func query(_ kind: GestureQuery, at pin: PagePosition) -> GestureRange? { query(kind, at: pin, toward: nil) }
    func line(at pin: PagePosition) -> GestureRange? { query(.line, at: pin) ?? query(.fullLine, at: pin) }
}
