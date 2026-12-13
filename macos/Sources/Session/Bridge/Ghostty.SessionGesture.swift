import Darwin
import GhosttyKit

extension Ghostty.SurfaceCallbackContext {
    func stopGesture(in grid: TerminalGrid) {
        guard gesture.anchor != nil else { return }
        var ignored = GestureRange()
        _ = gesture.handle(.reset, input: .init(), host: ScreenGesture(grid: grid, view: grid.textView()), result: &ignored)
    }

    /// Timer and pressure events originate on the main actor without the lock.
    func advanceGesture(_ kind: GestureState.Event) -> Bool {
        guard let channel = sessionGrid else { return false }
        return channel.read(demand: true) {
            let target = pointerTarget(channel.grid).host
            return moveSelection(kind, in: target, position: nil)
        }
    }

    @discardableResult
    func applySelection(_ selection: GestureRange?, in grid: TerminalGrid) -> Bool {
        let result = grid.installSelection(selection)
        guard result != .failed else { return false }
        if result == .changed { view?.selectionDidChange() }
        wakeRenderer()
        return true
    }

    func moveSelection(_ kind: GestureState.Event, in target: ScreenGesture,
                       position: UnsafePointer<PagePosition>?, output: Bool = false) -> Bool {
        let layout = status.pointee.layout
        let geometry = layout.geometry
        var input = GestureInput()
        input.pin = position
        input.time = .init(low: clock_gettime_nsec_np(CLOCK_UPTIME_RAW), high: 0, present: true)
        input.interval = selectionPolicy.repeatInterval
        input.distance = Double(geometry.cell.width)
        input.x = Double(status.pointee.pointer_x)
        input.y = Double(status.pointee.pointer_y)
        input.height = geometry.screen.height
        // First click selects cells, second words, third lines or shell output.
        input.behaviors = 1 << 2 | (output ? 3 : 2) << 4
        input.pixels = .init(clickX: 0, dragX: input.x, columns: UInt32(layout.grid.columns),
                             cellWidth: geometry.cell.width, paddingLeft: geometry.padding.left, rectangle: rectangleDrag)
        var span = GestureRange()
        let outcome = gesture.handle(kind, input: input, host: target, result: &span)
        status.pointee.selection_scroll_active = gesture.autoscroll != 0
        if outcome == .noMemory { return false }
        if kind == .release {
            _ = capturePointerCopy(automatic: true)
            return !gesture.dragged
        }
        if outcome == .selection { return applySelection(span, in: target.grid) }
        if (kind == .press && gesture.count == 1) || (kind == .drag || kind == .tick) && gesture.validAnchor(in: target.screens) != nil {
            return applySelection(nil, in: target.grid)
        }
        return kind != .pressure
    }
}
