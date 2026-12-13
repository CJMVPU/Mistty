// Navigation reads resident page dimensions. Only shell prompt commands
// need the packed row headers, which may restore cold history on demand.
nonisolated extension ScreenViewport {
    enum Mode: UInt8 { case active, top, pin }
    private var location: Mode {
        get { Mode(rawValue: mode)! }
        set { mode = newValue.rawValue }
    }
    private var activeOffset: Int { total - height }
    var active: PagePosition {
        PagePosition.locate(edge: chain.last!, distance: UInt(height), fromEnd: true, dimensions: dimensions)!
    }
    var current: PagePosition {
        switch location {
        case .active: active
        case .top: PagePosition(node: chain.first, y: 0, x: 0, garbage: false)
        case .pin: anchor.pointee
        }
    }

    private func isActive(_ pin: PagePosition) -> Bool { active.rowDistance(to: pin, dimensions: dimensions) >= 0 }

    private mutating func pin(_ target: PagePosition, preferTop: Bool) {
        if isActive(target) {
            location = .active
        } else if preferTop && target.node == chain.first && target.y == 0 {
            location = .top
        } else {
            anchor.pointee = target
            location = .pin
            cached = false
        }
    }

    private mutating func move(_ amount: UInt, forward: Bool) {
        if location == .pin {
            guard amount != 0 else { return }
            if cached {
                if forward && amount >= UInt(activeOffset - offset) { location = .active; return }
                if !forward && amount > UInt(offset) { location = .top; return }
            }
            var target = anchor.pointee
            if target.moveRows(amount, dimensions: dimensions, forward: forward) != 0 {
                location = forward ? .active : .top
            } else if forward && !cached && isActive(target) {
                location = .active
            } else {
                anchor.pointee = target
                if cached { offset += forward ? Int(amount) : -Int(amount) }
            }
        } else {
            guard (forward ? location == .top : location == .active) && amount > 0 else { return }
            var target = current
            _ = target.moveRows(amount, dimensions: dimensions, forward: forward)
            pin(target, preferTop: true)
        }
    }

    private mutating func absolute(_ row: UInt) {
        if row == 0 {
            location = .top
        } else if row >= UInt(activeOffset) {
            location = .active
        } else {
            let fromEnd = Int(row) >= total / 2
            let edgeDistance = fromEnd ? UInt(total) - row : row
            let hasAnchor = location == .pin && cached
            if hasAnchor {
                let delta = Int(row) - offset
                if delta == 0 { return }
                if delta.magnitude <= edgeDistance {
                    _ = anchor.pointee.moveRows(delta.magnitude, dimensions: dimensions, forward: delta > 0)
                    offset = Int(row)
                    return
                }
            }
            let edge = fromEnd ? chain.last! : chain.first!
            var target = PagePosition.locate(edge: edge, distance: edgeDistance, fromEnd: fromEnd, dimensions: dimensions)!
            if hasAnchor && anchor.pointee.x != 0 {
                target.x = min(anchor.pointee.x, UInt16(PageDimensions(target.node!, offset: dimensions).columns - 1))
            }
            anchor.pointee = target
            location = .pin
            offset = Int(row)
            cached = true
        }
    }

    mutating func shiftCache(on node: PageChain.Page, from start: UInt16, through end: UInt16, crossesPage: Bool) {
        guard location == .pin, cached, anchor.pointee.node == node else { return }
        let y = anchor.pointee.y
        if y >= start && y <= end && (y > 0 || crossesPage) { offset -= 1 }
    }

    enum Action: UInt8 { case active, top, pin, absolute, up, down, previousPrompt, nextPrompt, removed }

    mutating func navigate(_ action: Action, amount: UInt, target: PagePosition?) {
        switch action {
        case .active: location = .active
        case .top: location = .top
        case .pin: pin(target!, preferTop: true)
        case .absolute: absolute(amount)
        case .up, .down: move(amount, forward: action == .down)
        case .previousPrompt, .nextPrompt:
            var prompts = ScreenPrompts(reader: reader)
            if let target = prompts.jump(from: current, count: amount, forward: action == .nextPrompt) {
                pin(target, preferTop: false)
            }
        case .removed:
            anchor.pointee.garbage = false
            if location != .active && isActive(current) {
                location = .active
            } else if location == .pin && cached {
                if UInt(offset) < amount { location = .top } else { offset -= Int(amount) }
            }
        }
    }
}

nonisolated extension UnsafeMutablePointer where Pointee == ScreenGridStorage {
    func navigate(_ action: ScreenViewport.Action, amount: UInt, target: PagePosition?, reader: UnsafePointer<ScreenPageReader>) {
        guard pointee.limits.bytes.explicit_limit != 0 else { pointee.viewport = ScreenViewport.Mode.active.rawValue; return }
        let anchor = UnsafeMutableRawPointer(pointee.viewport_pin!).assumingMemoryBound(to: PagePosition.self)
        var viewport = ScreenViewport(chain: pointee.pages, anchor: anchor, reader: reader, dimensions: reader.pointee.dimensions,
                                      total: pointee.total_rows, height: Int(pointee.rows), offset: pointee.viewport_pin_row_offset.value,
                                      mode: pointee.viewport, cached: pointee.viewport_pin_row_offset.valid)
        viewport.navigate(action, amount: amount, target: target)
        pointee.viewport = viewport.mode
        pointee.viewport_pin_row_offset = .init(value: viewport.cached ? viewport.offset : 0, valid: viewport.cached)
        let before = pointee.page_compression.activity_serial
        pointee.page_compression = .init()
        pointee.page_compression.activity_serial = before
        HistoryRowCount.mark(&pointee.page_compression.activity_serial)
    }
}

/// Both pointer-driven scrolling and queued commands operate on the active
/// screen under the grid lock. Never cache these pointers across a screen switch.
nonisolated struct ViewportNavigation {
    let grid: UnsafeMutablePointer<ScreenGridStorage>
    let reader: UnsafePointer<ScreenPageReader>
    let dirty: UnsafeMutablePointer<Bool>
    let serial: UnsafeMutablePointer<UInt64>
    let animate: UnsafeMutablePointer<Bool>
    let fraction: UnsafeMutablePointer<Double>

    func move(_ action: ScreenViewport.Action, _ amount: UInt) {
        // Prompt jumps preserve the current wheel animation.
        if action != .previousPrompt && action != .nextPrompt {
            serial.pointee &+= 1
            animate.pointee = false
            fraction.pointee = 0
        }
        dirty.pointee = true
        grid.navigate(action, amount: amount, target: nil, reader: reader)
    }
}

nonisolated extension TerminalGrid {
    var navigation: ViewportNavigation {
        let fields = activeStorage.scroll
        return .init(grid: fields.history.grid, reader: fields.access.pointer(to: \.reader)!, dirty: fields.images_dirty,
                     serial: state.pointer(to: \.scroll_state.viewport_serial)!,
                     animate: state.pointer(to: \.scroll_state.viewport_animate)!,
                     fraction: state.pointer(to: \.scroll_state.viewport_fraction)!)
    }
}

nonisolated extension SurfaceTextView {
    func navigateViewport(_ action: ScreenViewport.Action, _ amount: UInt) {
        let target = ViewportNavigation(grid: grid, reader: pages.reader, dirty: images_dirty,
                                        serial: scroll_serial, animate: scroll_animate, fraction: scroll_fraction)
        target.move(action, amount)
    }
}
