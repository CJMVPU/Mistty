import Foundation

enum SelectionRegression {
    typealias Cells = (UInt16, UInt16, UInt16, UInt16)

    static func run() throws {
        try geometry()
        let replay = try ReplayGrid(columns: 20, rows: 5)
        replay.feed(Data("alpha beta\r\none two\r\n\r\nnext".utf8))
        try [UInt32(32)].withUnsafeBufferPointer { delimiters in
            var view = replay.grid.textView()
            view.word_chars = delimiters.baseAddress
            view.word_count = delimiters.count
            let host = ScreenGesture(grid: replay.grid, view: view)
            try clicks(host)
            try lifetime(replay, host)
        }
        try scroll()
        try output()
    }

    private static func hit(_ host: ScreenGesture, _ x: UInt16, _ y: UInt16) throws -> PagePosition {
        var view = host.view
        view.mouse_x = x
        view.mouse_y = y
        guard let pin = ScreenGesture(grid: host.grid, view: view).hit else { throw ReplayError("No cell at \(x),\(y)") }
        return pin
    }

    private static func geometry() throws {
        let replay = try ReplayGrid(columns: 10, rows: 5)
        let host = ScreenGesture(grid: replay.grid, view: replay.grid.textView())
        func drag(_ x: Double, _ row: UInt16, _ dx: Double, _ dr: UInt16, _ rectangle: Bool, _ expected: Cells?) throws {
            var start = try hit(host, UInt16(x), row)
            var end = try hit(host, UInt16(dx), dr)
            let pixels = DragPixels(clickX: floor(x * 10) + 5, dragX: floor(dx * 10) + 5,
                                    columns: 10, cellWidth: 10, paddingLeft: 5, rectangle: rectangle)
            let selected = pixels.select(start: &start, end: &end, dimensions: host.dimensions)
            try check(selected == (expected != nil), "Selection threshold \(x),\(row) to \(dx),\(dr)")
            if let expected {
                try check((start.x, start.y, end.x, end.y) == expected, "Drag \(x),\(row) to \(dx),\(dr) rect \(rectangle)")
            }
        }
        try drag(3.0, 3, 3.9, 3, false, (3, 3, 3, 3))
        try drag(3.0, 3, 5.9, 3, false, (3, 3, 5, 3))
        try drag(3.0, 3, 5.0, 3, false, (3, 3, 4, 3))
        try drag(3.9, 3, 5.9, 3, false, (4, 3, 5, 3))
        try drag(3.9, 3, 5.0, 3, false, (4, 3, 4, 3))
        try drag(3.0, 3, 3.1, 3, false, nil)
        try drag(3.8, 3, 3.9, 3, false, nil)
        try drag(3.9, 3, 4.0, 3, false, nil)
        try drag(3.9, 3, 3.0, 3, false, (3, 3, 3, 3))
        try drag(5.9, 3, 3.0, 3, false, (5, 3, 3, 3))
        try drag(5.9, 3, 3.9, 3, false, (5, 3, 4, 3))
        try drag(5.0, 3, 3.0, 3, false, (4, 3, 3, 3))
        try drag(5.0, 3, 3.9, 3, false, (4, 3, 4, 3))
        try drag(3.1, 3, 3.0, 3, false, nil)
        try drag(3.9, 3, 3.8, 3, false, nil)
        try drag(4.0, 3, 3.9, 3, false, nil)
        try drag(9.9, 2, 0.0, 4, false, (0, 3, 9, 3))
        try drag(0.0, 4, 9.9, 2, false, (9, 3, 0, 3))
        try drag(3.0, 2, 3.9, 4, true, (3, 2, 3, 4))
        try drag(3.0, 2, 5.9, 4, true, (3, 2, 5, 4))
        try drag(3.0, 2, 5.0, 4, true, (3, 2, 4, 4))
        try drag(3.9, 2, 5.9, 4, true, (4, 2, 5, 4))
        try drag(3.9, 2, 5.0, 4, true, (4, 2, 4, 4))
        try drag(3.0, 2, 3.1, 4, true, nil)
        try drag(3.8, 2, 3.9, 4, true, nil)
        try drag(3.9, 2, 4.0, 4, true, nil)
        try drag(3.9, 2, 3.0, 4, true, (3, 2, 3, 4))
        try drag(5.9, 2, 3.0, 4, true, (5, 2, 3, 4))
        try drag(5.9, 2, 3.9, 4, true, (5, 2, 4, 4))
        try drag(5.0, 2, 3.0, 4, true, (4, 2, 3, 4))
        try drag(5.0, 2, 3.9, 4, true, (4, 2, 4, 4))
        try drag(3.1, 2, 3.0, 4, true, nil)
        try drag(3.9, 2, 3.8, 4, true, nil)
        try drag(4.0, 2, 3.9, 4, true, nil)
        try drag(9.9, 2, 0.0, 4, true, (9, 2, 0, 4))
        try drag(0.0, 4, 9.9, 2, true, (0, 4, 9, 2))
        for (cols, width, expected): (UInt32, UInt32, Bool) in [(0, 10, false), (10, 0, false),
                                                              (10, 10, true), (.max, .max, true)] {
            var start = try hit(host, 0, 0)
            var end = try hit(host, 9, 1)
            let pixels = DragPixels(clickX: -.infinity, dragX: .infinity, columns: cols, cellWidth: width)
            let selected = pixels.select(start: &start, end: &end, dimensions: host.dimensions)
            try check(selected == expected, "Clamped geometry \(cols) x \(width)")
        }
    }

    private final class Driver {
        var host: ScreenGesture
        var state = GestureState()
        var behaviors: UInt8 = 36
        var range = GestureRange()
        init(_ host: ScreenGesture) { self.host = host }
        deinit { reset() }

        func reset() {
            _ = state.handle(.reset, input: .init(), host: host, result: &range)
        }

        @discardableResult
        func send(_ event: GestureState.Event, _ x: UInt16 = 1, _ y: UInt16 = 0,
                  pixelX: Double? = nil, pixelY: Double = 20, time: Int64? = 0,
                  expect: Cells? = nil) throws -> GestureState.Outcome {
            var pin = try hit(host, x, y)
            var input = GestureInput()
            if let time { input.time = GestureTime(low: UInt64(bitPattern: time), high: time < 0 ? -1 : 0, present: true) }
            input.interval = 100
            input.distance = 10
            input.x = pixelX ?? Double(x) * 10
            input.y = pixelY
            input.height = 100
            input.behaviors = behaviors
            input.pixels = DragPixels(dragX: input.x, columns: 20, cellWidth: 10)
            let outcome = withUnsafePointer(to: &pin) { pointer in
                input.pin = pointer
                return state.handle(event, input: input, host: host, result: &range)
            }
            if let expect {
                let actual = (range.start.x, range.start.y, range.end.x, range.end.y)
                try check(outcome == .selection && actual == expect && !range.rectangle,
                          "\(event) at \(x),\(y) got \(outcome) \(actual), expected \(expect)")
            }
            return outcome
        }
    }

    private static func clicks(_ host: ScreenGesture) throws {
        let driver = Driver(host)
        let initial = try driver.send(.drag)
        try check(initial == .empty, "Drag before press")
        try driver.send(.press)
        try check(driver.state.anchor?.pointee.x == 1 && driver.state.count == 1, "Initial anchor")
        try driver.send(.press, expect: (0, 0, 4, 0))
        try driver.send(.drag, 7, 0, expect: (0, 0, 9, 0))
        try driver.send(.drag, 5, 0, expect: (0, 0, 5, 0))
        try driver.send(.drag, 15, 0, expect: (0, 0, 9, 0))
        try driver.send(.press, expect: (0, 0, 9, 0))
        try driver.send(.drag, 2, 1, expect: (0, 0, 6, 1))
        try driver.send(.drag, 2, 2, expect: (0, 0, 19, 2))
        try driver.send(.press)
        try check(driver.state.count == 3, "Triple click clamp")
        driver.reset()
        driver.behaviors = 1
        try driver.send(.press, 7, 0, expect: (6, 0, 9, 0))
        try driver.send(.drag, 2, 0, expect: (0, 0, 9, 0))
        driver.reset()
        driver.behaviors = 2
        try driver.send(.press, 3, 1, expect: (0, 1, 6, 1))
        try driver.send(.drag, 0, 0, expect: (0, 0, 6, 1))
        driver.reset()
        driver.behaviors = 36
        try driver.send(.press)
        try driver.send(.pressure, expect: (0, 0, 4, 0))
        try check(driver.state.dragged && driver.state.anchor == nil, "Deep press consumes drag")
        try driver.send(.press)
        try driver.send(.drag, pixelX: 19, expect: (1, 0, 1, 0))
        try check(driver.state.dragged, "Same cell threshold")
        for (height, side): (Double, UInt8) in [(0, 1), (1, 1), (2, 0), (99, 0), (100, 2)] {
            try driver.send(.drag, 4, 1, pixelY: height)
            try check(driver.state.autoscroll == side, "Autoscroll at \(height)")
        }
        try driver.send(.release, 4, 1)
        try check(driver.state.dragged && driver.state.autoscroll == 0, "Release after drag")
        for (start, end, x, count): (Int64?, Int64?, Double, UInt8) in [
            (nil, 2, 10, 1), (2, nil, 10, 1), (0, 101, 10, 1), (10, 9, 10, 1), (1, 2, 25, 1),
            (-20, 80, 10, 2), (-2, 1, .nan, 2), (-1, 2, .infinity, 1)
        ] {
            driver.reset()
            try driver.send(.press, time: start)
            try driver.send(.press, pixelX: x, time: end)
            try check(driver.state.count == count, "Repeat at \(x) expected \(count)")
        }
    }

    private final class FailingHost: GestureProvider {
        let host: ScreenGesture
        init(_ host: ScreenGesture) { self.host = host }
        var screens: TerminalScreens { host.screens }
        var dimensions: Int { host.dimensions }
        var released: [UnsafeMutableRawPointer] = []
        func track(_ pin: UnsafePointer<PagePosition>) -> UnsafeMutablePointer<PagePosition>? { nil }
        func untrack(_ screen: UnsafeMutableRawPointer, _ pin: UnsafeMutablePointer<PagePosition>) {
            released.append(screen)
            host.untrack(screen, pin)
        }
        func scroll(_ delta: Int8, _ pin: inout PagePosition) -> Bool { false }
        func query(_ kind: GestureQuery, at pin: PagePosition, toward: PagePosition?) -> GestureRange? { nil }
    }

    private static func lifetime(_ replay: ReplayGrid, _ host: ScreenGesture) throws {
        let driver = Driver(host)
        try driver.send(.press)
        try driver.send(.drag, 4, 0, pixelY: 0)
        replay.feed(Data("\u{1b}[?1049h".utf8))
        driver.host = ScreenGesture(grid: replay.grid, view: replay.grid.textView())
        let invalid = try driver.send(.drag, 1, 0)
        try check(invalid == .empty && driver.state.validAnchor(in: driver.host.screens) == nil, "Invalidated drag")
        try driver.send(.tick)
        try check(driver.state.anchor == nil && driver.state.autoscroll == 0, "Invalidated tick")
        try driver.send(.press)
        replay.feed(Data("\u{1b}[?1049l".utf8))
        driver.host = host
        try driver.send(.release)
        try check(driver.state.dragged, "Release on new screen")
        try driver.send(.press)
        try check(driver.state.count == 1 && driver.state.screen == 0, "Screen switch")
        driver.reset()
        try check(driver.state.anchor == nil, "Anchor released")
        try driver.send(.press)
        replay.feed(Data("\u{1b}[?1049h".utf8))
        driver.host = ScreenGesture(grid: replay.grid, view: replay.grid.textView())
        let failing = FailingHost(driver.host)
        var pin = try hit(driver.host, 0, 0)
        let outcome = withUnsafePointer(to: &pin) {
            driver.state.handle(.press, input: .init(pin: $0), host: failing, result: &driver.range)
        }
        try check(outcome == .noMemory && failing.released == [host.screens.primary!]
                  && driver.state.count == 0 && driver.state.anchor == nil, "Release previous anchor on allocation failure")
        try driver.send(.press)
        try check(driver.state.count == 1 && driver.state.screen == 1, "Retry alternate anchor")
    }

    private static func scroll() throws {
        let replay = try ReplayGrid(columns: 20, rows: 5, budget: 1_000_000)
        replay.feed(Data(String(repeating: "one\r\n", count: 20).utf8))
        let host = ScreenGesture(grid: replay.grid, view: replay.grid.textView())
        let driver = Driver(host)
        let old = try hit(host, 0, 0)
        try driver.send(.press, 1, 2)
        try driver.send(.drag, 0, 0, pixelY: 0)
        let result = try driver.send(.tick, 0, 0, pixelY: 0)
        let top = try hit(host, 0, 0)
        try check(result == .selection && top.precedes(old) && driver.range.end.y == top.y, "Tick uses scrolled pin")
    }

    private static func output() throws {
        let replay = try ReplayGrid(columns: 10, rows: 6)
        replay.feed(Data("out1\r\n\u{1b}]133;A\u{7}$ \u{1b}]133;B\u{7}cmd\r\n\u{1b}]133;C\u{7}out2".utf8))
        let driver = Driver(ScreenGesture(grid: replay.grid, view: replay.grid.textView()))
        driver.behaviors = 3
        try driver.send(.press, expect: (0, 0, 3, 0))
        try driver.send(.drag, 1, 2, expect: (0, 0, 3, 2))
    }
}
