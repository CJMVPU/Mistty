import GhosttyKit

/// A synchronous input borrow holds the live grid and screen steady. PTY writes
/// and wire mouse reports use the surface's existing writer and modifier state.
nonisolated struct SurfaceGridInput: TerminalWheel.Target {
    let view: SurfaceTextView
    let source: ghostty_surface_input_s
    let grid: TerminalGrid
    let policy: SessionInputPolicy
    let modifiers: UInt16
    let width: UInt32
    let wheel: WheelOutput?
    let pointerY: Float
    private var screen: ScreenResources { grid.activeStorage }

    func setFocused(_ value: Bool) {
        if value { grid.state.pointee.flags |= TerminalGridFlags.focused } else { grid.state.pointee.flags &= ~TerminalGridFlags.focused }
    }

    func setVisible(_ value: Bool) -> Bool {
        if value { grid.state.pointee.flags |= TerminalGridFlags.visible } else { grid.state.pointee.flags &= ~TerminalGridFlags.visible }
        return grid.modes.pointee.enabled(.reportVisibility)
    }

    var kittyPasteEvents: Bool { grid.modes.pointee.enabled(.kittyPasteEvents) }
    var bracketedPaste: Bool { grid.modes.pointee.enabled(.bracketedPaste) }
    func scrollToBottom() { view.navigateViewport(.active, 0) }
    var mouseCaptured: Bool { grid.modes.pointee.mouse_tracking != MouseTracking.disabled.rawValue }
    var settings: TerminalWheel.Settings {
        let modes = grid.modes.pointee
        return .init(width: Double(view.cell_width), height: Double(view.cell_height), preciseMultiplier: policy.precise,
                     discreteMultiplier: policy.discrete, reportsMouse: policy.reporting && mouseCaptured,
                     alternateScroll: view.alternate && !mouseCaptured && modes.enabled(.mouseAlternateScroll),
                     applicationKeys: modes.enabled(.cursorKeys), smooth: policy.smooth)
    }

    var composition: CompositionGeometry {
        .init(cell_width: view.cell_width, cell_height: view.cell_height, terminal_width: width,
              left: view.left, top: view.top, scale_x: view.scale_x, scale_y: view.scale_y, cursor_x: screen.scroll.cursor.pointee.x,
              cursor_y: screen.scroll.cursor.pointee.y, columns: view.grid.pointee.cols)
    }
    var selected: Bool { screen.selection.pointee.start != nil }
    @discardableResult func clearSelection() -> Bool {
        if selected {
            screen.selection.pointee.replace(with: .init(), in: &view.grid.pointee.tracked_pins)
            screen.dirty.pointee |= 1
        }
        return true
    }
    func publish(marked: TerminalPreedit?, hasText: Bool) {
        replaceTerminalPreedit(source.preedit, marked.map { Unmanaged.passUnretained($0).toOpaque() }, hasText,
                              policy.clearOnTyping) { clearSelection() }
        grid.state.pointee.flags |= TerminalGridFlags.preedit
    }

    func send(key: StaticString, count: UInt) {
        wheel?.requests.append((.key(key), count))
    }
    func report(button: TerminalMouseButton, count: UInt) -> Bool {
        guard let wheel else { return false }
        let mode = grid.modes.pointee
        let request = ghostty_pointer_report_s(y: pointerY, button: button.rawValue, action: 0,
                                               tracking: mode.mouse_tracking, format: mode.mouse_format)
        wheel.requests.append((.report(request, modifiers), count))
        return true
    }
    func viewport() -> (position: Double, last: Double) {
        let grid = view.grid!
        guard grid.pointee.limits.bytes.explicit_limit != 0 else { return (0, 0) }
        let last = grid.pointee.total_rows - Int(grid.pointee.rows)
        let row: Int
        switch ScreenViewport.Mode(rawValue: grid.pointee.viewport)! {
        case .active: row = last
        case .top: row = 0
        case .pin:
            if grid.pointee.viewport_pin_row_offset.valid { row = grid.pointee.viewport_pin_row_offset.value } else {
                row = grid.pointee.viewport_pin.pointee.coordinates.absoluteRow(last: grid.pointee.pages.last!, total: grid.pointee.total_rows,
                                                                                 dimensions: view.pages.reader.pointee.dimensions)
                grid.pointee.viewport_pin_row_offset = .init(value: row, valid: true)
            }
        }
        return (Double(row) - view.scroll_fraction.pointee, Double(last))
    }
    func scroll(by rows: Int, animate: Bool) {
        view.navigateViewport(rows < 0 ? .up : .down, rows.magnitude)
        if animate {
            view.scroll_animate.pointee = true
            view.scroll_precision.pointee = false
            view.scroll_serial.pointee &+= 1
        }
    }
    func scroll(to row: UInt, position: Double) {
        view.navigateViewport(.absolute, row)
        view.scroll_fraction.pointee = viewport().position - position
        view.scroll_animate.pointee = true
        view.scroll_precision.pointee = true
        view.scroll_serial.pointee &+= 1
    }
}

extension Ghostty.Surface {
    @MainActor func withInput(wheel: Bool = false, _ action: (SurfaceGridInput) -> Bool) {
        if wheel { callbackContext.showPointer() }
        let output = wheel ? WheelOutput() : nil
        callbackContext.withGrid { grid in
            let layout = callbackContext.status.pointee.layout
            let size = layout.geometry
            let width = max(0, Int(size.screen.width) - Int(size.padding.left) - Int(size.padding.right))
            let source = callbackContext.inputSource
            let view = grid.textView(layout: layout, input: source)
            let input = SurfaceGridInput(view: view, source: source, grid: grid, policy: callbackContext.inputPolicy,
                                         modifiers: callbackContext.pointer.mods, width: UInt32(width),
                                         wheel: output, pointerY: callbackContext.status.pointee.pointer_y)
            let wasSelected = input.selected
            let redraw = action(input)
            if wasSelected && !input.selected { callbackContext.view?.selectionDidChange() }
            return redraw
        }
        if let output { callbackContext.sendWheel(output) }
    }
}

nonisolated extension TerminalGrid {
    func textView(layout: ghostty_pane_layout_s, input: ghostty_surface_input_s) -> SurfaceTextView {
        var view = textView()
        view.cell_width = layout.geometry.cell.width
        view.cell_height = layout.geometry.cell.height
        view.baseline = input.baseline
        view.left = layout.geometry.padding.left
        view.top = layout.geometry.padding.top
        view.scale_x = layout.scale_x
        view.scale_y = layout.scale_y
        view.word_chars = input.word_chars
        view.word_count = input.word_count
        return view
    }
}
