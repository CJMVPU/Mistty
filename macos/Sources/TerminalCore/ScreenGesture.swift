/// Session holds the grid lock across a gesture. Releasing an old anchor must
/// use the screen that created the pin, including across a screen switch.
nonisolated struct ScreenGesture: GestureProvider {
    let grid: TerminalGrid
    let view: SurfaceTextView

    var screens: TerminalScreens { grid.screens.pointee }
    var dimensions: Int { view.pages.reader.pointee.dimensions }

    func track(_ pin: UnsafePointer<PagePosition>) -> UnsafeMutablePointer<PagePosition>? {
        guard let slot = TrackedPins.create(&view.grid.pointee.tracked_pins, grid.activeStorage.page_allocator) else { return nil }
        slot.pointee.setPosition(pin.pointee)
        return UnsafeMutableRawPointer(slot).assumingMemoryBound(to: PagePosition.self)
    }

    func untrack(_ screen: UnsafeMutableRawPointer, _ pin: UnsafeMutablePointer<PagePosition>) {
        let resources = grid.lifetime.storage(of: screen)
        TrackedPins.release(&resources.grid.grid.pointee.tracked_pins,
                            UnsafeMutableRawPointer(pin).assumingMemoryBound(to: TrackedPinSlot.self))
    }

    var hit: PagePosition? {
        var pin = SurfaceTextRead(view: view).viewport
        guard view.mouse_y < view.grid.pointee.rows, pin.moveRows(UInt(view.mouse_y), dimensions: dimensions, forward: true) == 0,
              UInt(view.mouse_x) < PageDimensions(pin.node!, offset: dimensions).columns else { return nil }
        pin.x = view.mouse_x
        return pin
    }

    func scroll(_ delta: Int8, _ pin: inout PagePosition) -> Bool {
        view.navigateViewport(delta < 0 ? .up : .down, UInt(delta.magnitude))
        guard let position = hit else { return false }
        pin = position
        return true
    }

    func query(_ kind: GestureQuery, at pin: PagePosition, toward: PagePosition?) -> GestureRange? {
        func select(_ kind: UInt8, _ values: UnsafePointer<UInt32>?, _ count: Int, semantic: Bool = false) -> GestureRange? {
            var content = ScreenContentSelection(query: ContentQuery(chain: view.grid.pointee.pages, reader: view.pages.reader,
                scalars: values, count: count, kind: kind, trim: values != nil, semantic: semantic))
            guard let span = content.select(from: pin, to: toward ?? pin) else { return nil }
            return .init(start: span.start, end: span.end, rectangle: false)
        }
        switch kind {
        case .word, .between: return select(kind.rawValue, view.word_chars, view.word_count)
        case .line:
            let whitespace: [UInt32] = [0, 32, 9]
            return whitespace.withUnsafeBufferPointer { select(2, $0.baseAddress, $0.count, semantic: true) }
        case .fullLine: return select(2, nil, 0, semantic: true)
        case .output: return select(4, nil, 0)
        }
    }

    func promptClick() -> [UInt8]? {
        let screen = grid.activeStorage
        let mode = screen.click.pointee
        guard mode != 0, grid.cursorAtPrompt, view.selection.start == nil, let position = hit else { return nil }
        let cursor = screen.scroll.cursor!
        var scan = ScreenPrompts(reader: view.pages.reader)
        var start: PagePosition? = cursor.pointee.page_pin.pointee
        guard let prompt = scan.next(from: &start, forward: false), !position.precedes(prompt) else { return nil }
        if mode <= 2 {
            let row = mode == 1 ? Int(view.mouse_y) : max(0, Int(view.mouse_y) - Int(prompt.y))
            return Array("\u{1b}[<0;\(Int(view.mouse_x) + 1);\(row + 1)M".utf8)
        }
        var rows = ScreenContentRows(reader: view.pages.reader)
        let offset = rows.promptClick(from: cursor, to: position)
        let prefix: UInt8 = grid.modes.pointee.enabled(.cursorKeys) ? 79 : 91
        let key: [UInt8] = [27, prefix, offset < 0 ? 68 : 67]
        return Array(Array(repeating: key, count: abs(offset)).joined())
    }
}
