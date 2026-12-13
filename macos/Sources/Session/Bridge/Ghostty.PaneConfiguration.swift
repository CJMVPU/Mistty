import GhosttyKit

extension Ghostty.SurfaceCallbackContext {
    /// Both queues take copies. No worker borrows mutable layout storage.
    func publishGeometry() -> Bool {
        let size = status.pointee.layout.geometry
        guard let channel = sessionGrid, workers?.io.enqueueResize(size) == true else { return false }
        guard channel.mailbox.push(.resize(size)) else { return false }
        wakeRenderer()
        return true
    }

    func resize(width: UInt32, height: UInt32) {
        let screen = status.pointee.layout.geometry.screen
        guard screen.width != width || screen.height != height else { return }
        status.pointee.layout.geometry.screen = .init(width: width, height: height)
        status.pointee.layout.layoutPadding()
        _ = publishGeometry()
    }

    func scale(x: Double, y: Double) {
        var layout = status.pointee.layout
        layout.scale_x = ghostty_pane_layout_s.normalizedScale(x)
        layout.scale_y = ghostty_pane_layout_s.normalizedScale(y)
        var font = layout.font
        font.xdpi = UInt16(clamping: Int(layout.scale_x * 72))
        font.ydpi = UInt16(clamping: Int(layout.scale_y * 72))
        guard font.xdpi != layout.font.xdpi || font.ydpi != layout.font.ydpi else {
            status.pointee.layout = layout
            return
        }
        guard loadFont(font, layout: layout) else { return }
        _ = publishGeometry()
    }

    func zoom(command: PaneZoom, amount: Float, defaults: ghostty_pane_defaults_s? = nil, plan: FontGridPlan? = nil) -> Bool {
        guard amount.isFinite else { return false }
        var layout = status.pointee.layout
        if let defaults { layout.apply(defaults) }
        var font = layout.font
        switch command {
        case .relative: font.points = min(255, max(1, font.points + max(-255, min(255, amount))))
        case .absolute: font.points = min(255, max(1, amount))
        case .reset: font.points = layout.default_points
        case .reload: if !layout.adjusted { font.points = min(255, max(1, layout.default_points)) }
        }
        if command != .reload { layout.adjusted = command != .reset }
        return loadFont(font, layout: layout, plan: plan)
    }

    func loadFont(_ font: ghostty_pane_font_s, layout proposed: ghostty_pane_layout_s? = nil, plan: FontGridPlan? = nil) -> Bool {
        #if CGHOSTTY_TESTING
        if refuseFontChangeForTesting { return false }
        #endif
        guard let channel = sessionGrid, let registry = fontRegistry, let plan = plan ?? fontPlan,
              let next = registry.acquire(plan, size: font) else { return false }
        var layout = proposed ?? status.pointee.layout
        layout.font = font
        layout.geometry.cell = next.cell
        layout.layoutPadding()

        let previous = host.pointee.pane_font
        if previous.key == next.key {
            registry.release(next.key)
        } else {
            // The consumer releases the previous lease after switching or
            // discarding the message. Until admission we still own both.
            guard channel.mailbox.push(.font(grid: next.grid, previous: previous.key, registry: registry)) else {
                registry.release(next.key)
                return false
            }
            host.pointee.pane_font = next
            wakeRenderer()
        }
        fontPlan = plan
        status.pointee.layout = layout
        guard workers?.io.enqueueResize(layout.geometry) == true else { return false }
        surface?.publishMetrics()
        return true
    }
}
