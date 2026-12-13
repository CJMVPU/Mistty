extension TerminalRuntime.SurfaceCallbackContext {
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
        layout.scale_x = PaneLayout.normalizedScale(x)
        layout.scale_y = PaneLayout.normalizedScale(y)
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

    func zoom(command: PaneZoom, amount: Float, defaults: PaneDefaults? = nil, plan: FontGridPlan? = nil) -> Bool {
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

    func loadFont(_ font: RasterFontSize, layout proposed: PaneLayout? = nil, plan: FontGridPlan? = nil) -> Bool {
        #if MISTTY_TESTING
        if refuseFontChangeForTesting { return false }
        #endif
        guard let channel = sessionGrid, let registry = fontRegistry, let plan = plan ?? fontPlan,
              let next = registry.acquire(plan, size: font) else { return false }
        var layout = proposed ?? status.pointee.layout
        layout.font = font
        layout.geometry.cell = next.cell
        layout.layoutPadding()

        if host.pointee.font !== next {
            guard channel.mailbox.push(.font(next)) else { return false }
            host.pointee.font = next
            wakeRenderer()
        }
        fontPlan = plan
        status.pointee.layout = layout
        guard workers?.io.enqueueResize(layout.geometry) == true else { return false }
        surface?.publishMetrics()
        return true
    }
}
