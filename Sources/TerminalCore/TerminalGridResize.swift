// Geometry is borrowed directly from the terminal. Pixel updates and synchronized
// output roll back together until the primary grid accepts the new dimensions.
nonisolated extension TerminalGeometry {
    init(columns: UInt16, rows: UInt16) {
        self.init(cols: columns, rows: rows, width_px: 0, height_px: 0,
                  scrolling_region: .init(top: 0, bottom: rows - 1, left: 0, right: columns - 1))
    }

    mutating func resetMargins() {
        scrolling_region = .init(top: 0, bottom: rows - 1, left: 0, right: cols - 1)
    }
}

nonisolated enum TerminalGridResize {
    private static let wraparound = TerminalMode.wraparound.mask
    private static let synchronizedOutput = TerminalMode.synchronizedOutput.mask
    private static let inBandReports = TerminalMode.inBandSizeReports.mask

    enum Status: UInt8 { case unchanged, resized, invalid, outOfMemory }
    private enum Stage: UInt8 { case tabs, primary, alternate, replacement }

    static func apply(_ request: GridSizeRequest, geometry: UnsafeMutablePointer<TerminalGeometry>,
                      modes: UnsafeMutablePointer<TerminalModeStorage>, screens: UnsafeMutablePointer<TerminalScreens>,
                      operations ops: GridResizeOperations) -> GridResizeResult {
        ops.invalidateScroll()
        guard request.cols > 0, request.rows > 0 else { return .init(.invalid) }
        let original = geometry.pointee
        let synchronized = modes.pointee.values & synchronizedOutput
        if request.has_pixels {
            geometry.pointee.width_px = UInt32(clamping: UInt64(request.cols) * UInt64(request.cell_width))
            geometry.pointee.height_px = UInt32(clamping: UInt64(request.rows) * UInt64(request.cell_height))
        }
        modes.pointee.values &= ~synchronizedOutput
        func committed(_ status: Status) -> GridResizeResult {
            .init(status, report: request.has_pixels && modes.pointee.values & inBandReports != 0)
        }
        guard request.cols != original.cols || request.rows != original.rows else { return committed(.unchanged) }

        // Updating only cell pixels leaves the accessibility document intact.
        // A real reflow can partially commit even when allocation later fails.
        ops.revision.pointee &+= 1

        // The old tabs and geometry stay intact until primary reflow commits.
        let changeTabs = request.cols != original.cols
        let tabsAllowed = !changeTabs || ops.allow?(Stage.tabs.rawValue) != false
        // Newly staged tabs belong to the resize allocator, which may differ
        // from the allocator of the bitmap being replaced.
        var resizeHeap = ops.buffers.pointee.heap
        resizeHeap.owner = ops.replacement.allocator
        var pendingTabs = changeTabs && tabsAllowed ? TerminalTabStorage.fresh(columns: Int(request.cols), heap: resizeHeap) : nil
        guard tabsAllowed, !changeTabs || pendingTabs != nil,
              ops.allow?(Stage.primary.rawValue) != false,
              ops.resize(ops.primary, reflow: modes.pointee.values & wraparound != 0, redraw: ops.redraw) else {
            pendingTabs?.close(resizeHeap)
            geometry.pointee = original
            modes.pointee.values = (modes.pointee.values & ~synchronizedOutput) | synchronized
            return .init(.outOfMemory)
        }

        if let alternate = ops.alternate,
           ops.allow?(Stage.alternate.rawValue) == false || !ops.resize(alternate, reflow: false, redraw: ScreenResize.Redraw.disabled.rawValue) {
            // Primary cannot roll back. An active alternate keeps its charset
            // across replacement. An inactive one is created lazily on next use.
            let active = screens.pointee.active == screens.pointee.alternate
            let charset = ops.charset(of: screens.pointee.alternate!).pointee
            if active { ops.invalidateScroll() }
            ops.report_replacement(false)
            screens.pointee.removeAlternate(ops.replacement.lifetime)
            if active, ops.allow?(Stage.replacement.rawValue) != false {
                if let replacement = screens.pointee.acquireAlternate(ops.replacement) {
                    replacement.charset.pointee = charset
                    ops.invalidateScroll()
                    screens.pointee.select(alternate: true)
                } else {
                    ops.report_replacement(true)
                }
            }
        }

        geometry.pointee.cols = request.cols
        geometry.pointee.rows = request.rows
        geometry.pointee.resetMargins()
        if let pendingTabs {
            ops.buffers.pointee.tabs.close(ops.buffers.pointee.heap)
            ops.buffers.pointee.tabs = pendingTabs
        }
        return committed(.resized)
    }
}

private nonisolated extension GridResizeOperations {
    func resize(_ input: UnsafeMutablePointer<ScreenResizeFields>, reflow: Bool, redraw: UInt8) -> Bool {
        var fields = input.pointee
        fields.grid.pointee.reflow = reflow
        fields.grid.pointee.pull_scrollback = pull_scrollback
        fields.redraw = redraw
        return ScreenResize(fields: fields).run()
    }

    func charset(of screen: UnsafeMutableRawPointer) -> UnsafeMutablePointer<UInt16> {
        replacement.lifetime.storage(of: screen).charset
    }

    func invalidateScroll() {
        scroll_epoch.pointee &+= 1
        viewport_fraction.pointee = 0
    }
}

private nonisolated extension GridResizeResult {
    init(_ status: TerminalGridResize.Status, report: Bool = false) {
        self.init(status: status.rawValue, report: report)
    }
}

nonisolated extension TerminalModeStorage {
    /// DECSET/DECRST 3 only requests a resize when DEC mode 40 permits it.
    mutating func selectColumnWidth(wide: Bool) -> UInt16 {
        let permitted = enabled(.enableMode3)
        set(.column132, enabled: permitted && wide)
        guard permitted else { return 0 }
        return wide ? 132 : 80
    }
}

private nonisolated extension ScreenResources {
    // Resize holds the grid lock. Only page positions are transient, the
    // enclosing register and list addresses stay fixed through a reflow.
    func withResizeFields(_ request: GridSizeRequest, report: @escaping @convention(c) (UInt8) -> Void,
                          _ body: (UnsafeMutablePointer<ScreenResizeFields>) -> GridResizeResult) -> GridResizeResult {
        let access = scroll.access!
        let cursor = scroll.cursor.pointee
        let pages = scroll.history.grid!
        var resize = PageGridResize(history: scroll.history, allocator: page_allocator,
            cursor_pin: UnsafeMutableRawPointer(cursor.page_pin!).assumingMemoryBound(to: TrackedPinSlot.self),
            width: request.cols, rows: request.rows, cursor_x: cursor.x, cursor_y: cursor.y,
            reflow: false, has_cursor: true, pull_scrollback: false,
            reader: access.pointer(to: \.reader), metrics: nil, report_reflow: report, allow_discard: nil)
        return withUnsafeMutablePointer(to: &resize) { input in
            var fields = ScreenResizeFields(grid: input, allow: nil, pins: images.pins, cursor: scroll.cursor, access: access,
                saved: has_saved.pointee ? saved : nil, tail: UnsafePointer(pages.pointer(to: \.pages.last)!),
                rows: UnsafePointer(pages.pointer(to: \.rows)!), cols: UnsafePointer(pages.pointer(to: \.cols)!),
                revision: scroll.revision, images_dirty: scroll.images_dirty, no_history: scroll.no_history, redraw: 0)
            return withUnsafeMutablePointer(to: &fields, body)
        }
    }
}

nonisolated extension TerminalGrid {
    func resize(_ request: GridSizeRequest, reportReflow: @escaping @convention(c) (UInt8) -> Void,
                reportReplacement: @escaping @convention(c) (Bool) -> Void) -> GridResizeResult {
        withAlternateFactory(columns: request.cols, rows: request.rows) { factory in
            primaryStorage.withResizeFields(request, report: reportReflow) { primary in
                func apply(_ alternate: UnsafeMutablePointer<ScreenResizeFields>?) -> GridResizeResult {
                    let flags = state.pointee.flags
                    let operations = GridResizeOperations(replacement: factory, primary: primary, alternate: alternate,
                        revision: state.pointer(to: \.accessibility_revision), scroll_epoch: state.pointer(to: \.scroll_state.epoch),
                        viewport_fraction: state.pointer(to: \.scroll_state.viewport_fraction), buffers: buffers,
                        report_replacement: reportReplacement, allow: nil, redraw: UInt8(flags & 3),
                        pull_scrollback: flags & TerminalGridFlags.pullScrollback != 0)
                    return TerminalGridResize.apply(request, geometry: geometry, modes: modes, screens: screens, operations: operations)
                }
                guard let alternate = alternateFields else { return apply(nil) }
                return alternate.withResizeFields(request, report: reportReflow) { apply($0) }
            }
        }
    }
}
