import GhosttyKit

/// Only the renderer publishes frames. Input reads one coherent frame under
/// the grid lock and replays any newer scroll events before hitting the page.
nonisolated struct PointerTarget {
    let host: ScreenGesture
    let source: ghostty_surface_input_s
    let reportY: Float?
    let pin: PagePosition?

    init(grid: TerminalGrid, input borrowed: ghostty_surface_input_s, frame: ScrollHitFrame, status: ghostty_session_status_s, smooth: Bool) {
        source = borrowed
        let layout = status.layout
        let size = layout.geometry
        let x = Double(status.pointer_x), y = Double(status.pointer_y)
        let width = Double(max(1, size.cell.width)), height = Double(max(1, size.cell.height))
        let left = Double(size.padding.left), top = Double(size.padding.top)
        let active = smooth && frame.width == size.screen.width && frame.height == size.screen.height
        var view = grid.textView(layout: layout, input: borrowed)
        let columns = view.grid.pointee.cols, rows = view.grid.pointee.rows
        func cell(_ pixel: Double, _ padding: Double, _ extent: Double, _ limit: UInt16) -> UInt16 {
            UInt16(min(Double(max(1, limit) - 1), max(0, (pixel - padding) / extent)))
        }
        let displayed = active ? frame.terminalY(atX: x, y: y, journal: nil) ?? y : y
        view.mouse_x = cell(x, left, width, columns)
        view.mouse_y = cell(displayed, top, height, rows)
        let target = ScreenGesture(grid: grid, view: view)
        host = target
        guard active else {
            reportY = status.pointer_y
            pin = target.hit
            return
        }
        let journal = grid.state.pointee.scroll_state
        let mapped = withUnsafeBytes(of: journal.events) { raw in
            let events = raw.bindMemory(to: ScrollEvent.self)
            return frame.terminalY(atX: x, y: y, journal: .init(events: events.baseAddress, capacity: events.count,
                serial: journal.serial, epoch: journal.epoch, cell_width: width, cell_height: height, left: left, top: top))
        }
        reportY = mapped.map { Float($0) }
        guard frame.count > 0, frame.epoch == journal.epoch, frame.alternate == view.alternate else {
            pin = target.hit
            return
        }
        guard let mapped else { pin = nil; return }
        if frame.alternate {
            view.mouse_y = cell(mapped, top, height, rows)
            pin = ScreenGesture(grid: grid, view: view).hit
        } else {
            let row = ((mapped - top) / height).rounded(.down) + Double(frame.viewport)
            guard row >= 0, row < Double(view.grid.pointee.total_rows),
                  var hit = PagePosition.locate(edge: view.grid.pointee.pages.first!, distance: UInt(row),
                                                fromEnd: false, dimensions: target.dimensions),
                  UInt(view.mouse_x) < PageDimensions(hit.node!, offset: target.dimensions).columns else { pin = nil; return }
            hit.x = view.mouse_x
            pin = hit
        }
    }
}

extension Ghostty.SurfaceCallbackContext {
    var inputSource: ghostty_surface_input_s {
        var input = host.pointee.io.pointee.input
        input.word_chars = wordCharacters.bytes.assumingMemoryBound(to: UInt32.self)
        input.word_count = wordCharacters.length / MemoryLayout<UInt32>.stride
        input.baseline = host.pointee.pane_font.grid.assumingMemoryBound(to: ghostty_font_grid_s.self).pointee.metrics.cell_baseline
        return input
    }

    func pointerTarget(_ grid: TerminalGrid) -> PointerTarget {
        .init(grid: grid, input: inputSource, frame: presentation.scrollHit.withLock { $0 }, status: status.pointee, smooth: inputPolicy.smooth)
    }
}
