nonisolated final class TerminalViewportFrame {
    let identity: ScreenIdentity.Content
    let origin: ScreenIdentity.Position
    let revision: UInt64
    let journal: FrameScrollJournal
    let total, offset: UInt64
    let palette: [UInt32]
    let background, foreground, cursorColor: UInt32
    let cursorStyle: UInt8
    let blinking, visible, password: Bool
    let mouse: FramePointer
    private(set) var cursorX: UInt16 = 0
    private(set) var cursorY = UInt16.max
    private(set) var wideTail = false
    private(set) var cursorWord: UInt64 = 0
    private(set) var rows = [TerminalViewportRow]()
    private(set) var selection = [ClosedRange<UInt16>?]()
    private(set) var links = [FrameLink]()

    init(grid: TerminalGrid, read: SurfaceTextRead, identity: ScreenIdentity.Content,
         mouse: FramePointer, previous: TerminalViewportFrame?) {
        self.identity = identity
        self.mouse = mouse
        let screen = grid.activeStorage
        let state = grid.state
        journal = state.pointee.scroll_state
        let view = read.view
        let pages = view.grid.pointee
        let reader = view.pages.reader.pointee
        let dimensions = reader.dimensions
        var pin = read.viewport
        origin = .init(pin)
        let dirty = TerminalGridFlags.clear | TerminalGridFlags.preedit | TerminalGridFlags.reverseColors | TerminalGridFlags.palette
        let verifyRows = previous?.identity.screen != identity.screen
        let redraw = state.pointee.flags & dirty != 0 || screen.dirty.pointee & ~1 != 0 ||
            previous?.origin != origin ||
            previous?.identity.alternate != identity.alternate || previous?.identity.generation != identity.generation ||
            previous?.identity.columns != identity.columns || previous?.identity.rows != identity.rows
        revision = (previous?.revision ?? 0) &+ (redraw ? 1 : 0)
        palette = redraw ? Array(UnsafeBufferPointer(start: grid.colors, count: 256)) : previous!.palette
        func color(_ source: TerminalDynamicColor) -> UInt32 {
            let value = source.override_rgb == .max ? source.default_rgb : source.override_rgb
            return value == .max ? .max : value & 0x00ff_ffff
        }
        let reverse = grid.modes.pointee.enabled(.reverseColors)
        let colors = state.pointee.colors
        background = color(reverse ? colors.foreground : colors.background)
        foreground = color(reverse ? colors.background : colors.foreground)
        cursorColor = color(colors.cursor)
        let cursor = screen.record.pointee.cursor
        cursorStyle = switch CursorShape(rawValue: cursor.cursor_style) {
        case .bar: RenderCursorStyle.bar
        case .underline: RenderCursorStyle.underline
        case .hollowBlock: RenderCursorStyle.hollow
        default: RenderCursorStyle.block
        }
        blinking = grid.modes.pointee.enabled(.cursorBlinking)
        visible = grid.modes.pointee.enabled(.cursorVisible)
        password = state.pointee.password_input
        func absolute(_ position: PagePosition) -> Int {
            position.absoluteRow(last: pages.pages.last!, total: pages.total_rows, dimensions: dimensions)
        }
        let height = Int(identity.rows)
        let top: Int = switch ScreenViewport.Mode(rawValue: pages.viewport)! {
        case .active: pages.total_rows - height
        case .top: 0
        case .pin: pages.viewport_pin_row_offset.valid ? pages.viewport_pin_row_offset.value : absolute(pin)
        }
        let history = pages.limits.bytes.explicit_limit != 0
        total = UInt64(history ? pages.total_rows : height)
        offset = history ? UInt64(top) : 0
        let range = read.bounds(.selection)
        var bounds = SelectionRows()
        if let range {
            bounds = .init(first: UInt32(absolute(range.start)), last: UInt32(absolute(range.end)), row: 0,
                           left: range.start.x, right: range.end.x, width: identity.columns)
        }
        let hover = mouse.present && mouse.mods == 8
        var pins = [PagePosition]()
        if hover { pins.reserveCapacity(height) }
        rows.reserveCapacity(height)
        selection.reserveCapacity(height)
        var page = reader.page(pin.node!)
        var pageDirty = page.pointee.dirty
        page.pointee.dirty = false
        for index in 0..<height {
            if index > 0 {
                let node = pin.node
                precondition(pin.moveRows(1, dimensions: dimensions, forward: true) == 0)
                if node != pin.node {
                    page = reader.page(pin.node!)
                    pageDirty = page.pointee.dirty
                    page.pointee.dirty = false
                }
            }
            if hover { pins.append(pin) }
            let header = UnsafeMutablePointer(mutating: page.pointee.rowHeaders) + Int(pin.y)
            if redraw || pageDirty || header.pointee & EraseRowFlag.dirty != 0 ||
                previous!.rows[index].position != ScreenIdentity.Position(pin) ||
                (verifyRows && !previous!.rows[index].matches(page: page, header: header.pointee)) {
                rows.append(.init(pin: pin, page: page, header: header.pointee, columns: Int(identity.columns)))
                header.pointee &= ~EraseRowFlag.dirty
            } else {
                rows.append(previous!.rows[index])
            }
            if cursor.page_pin.pointee.node == pin.node && cursor.page_pin.pointee.y == pin.y {
                cursorX = cursor.x
                cursorY = UInt16(index)
                cursorWord = cursor.page_cell.pointee
                wideTail = cursor.x > 0 && rows[index].text.cells[Int(cursor.x) - 1] & CellWord.wide == 1 << 42
            }
            var selected: ClosedRange<UInt16>?
            if var range {
                bounds.row = UInt32(top + index)
                if ScreenSelection.project(top: &range.start, bottom: &range.end, position: pin,
                                           rows: bounds, rectangle: range.rectangle), range.start.x <= range.end.x {
                    selected = range.start.x...range.end.x
                }
            }
            selection.append(selected)
        }
        if hover {
            pins.withUnsafeBufferPointer { pins in
                let viewport = ViewportHyperlinks(rows: pins, columns: identity.columns, access: grid.lifetime)
                _ = viewport.matches(x: mouse.x, y: UInt32(mouse.y)) { y, first, last in
                    for x in first...last { links.append(.init(x: x, y: y)) }
                    return true
                }
            }
        }
        state.pointee.flags &= ~dirty
        screen.dirty.pointee = 0
    }
}
