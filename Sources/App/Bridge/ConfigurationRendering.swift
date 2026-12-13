import Darwin

/// Style updates contain only values and the process-lifetime URL grammar.
/// Font feature bytes and paths are copied before the generation can close.
nonisolated extension ConfigurationDisplay {
    func openTypeFeatures() throws -> [OpenTypeFeature] {
        guard let strings = config.strings[field("font-feature").order] else { return [] }
        var features: [OpenTypeFeature] = []
        for bytes in strings.items {
            try bytes.withUnsafeBufferPointer { try OpenTypeFeature.read($0, into: &features) }
        }
        return features
    }

    func wallpaper() -> TerminalWallpaper.Style {
        let first = config.paths[field("background-image").order]?.entries.first
        return .init(path: first.flatMap { String(bytes: $0.bytes, encoding: .utf8) }, optional: first?.optional ?? false,
                     opacity: Float(bitPattern: UInt32(config["background-image-opacity"])),
                     position: UInt8(truncatingIfNeeded: config["background-image-position"]),
                     fit: UInt8(truncatingIfNeeded: config["background-image-fit"]), tiled: bits("background-image-repeat") != 0)
    }

    private func paintSource(_ key: String) -> UInt32 {
        let raw = UInt32(config[field(key)])
        if raw == .max { return UInt32(TerminalLimits.rowDefault) }
        // Stored colors have red in the high byte. The renderer expects red first.
        if raw >> 24 == 0 { return raw.byteSwapped >> 8 }
        if raw >> 24 == 2 { return UInt32(TerminalLimits.rowCellBackground) }
        return UInt32(TerminalLimits.rowCellForeground)
    }

    func renderOptions() -> RenderTextStyle {
        var style = RenderTextStyle()
        let background = UInt32(bits("background"))
        let opacity = min(1, max(0, Double(bitPattern: config["background-opacity"])))
        style.background = .init(x: UInt8(background >> 16), y: UInt8(truncatingIfNeeded: background >> 8),
                                 z: UInt8(truncatingIfNeeded: background), w: UInt8((opacity * 255).rounded()))
        style.min_contrast = Float(Double(bitPattern: config["minimum-contrast"]))
        style.display_p3 = UInt8(truncatingIfNeeded: config["window-colorspace"]) == 1
        let blending = UInt8(truncatingIfNeeded: config["alpha-blending"])
        style.linear_blending = blending != 0
        style.linear_correction = blending == 2
        style.compress = bits("scrollback-compression") != 0
        style.link_url = config.links
        style.cursor_effect = bits("cursor-effect") != 0
        style.scroll_output = bits("scroll-to-bottom") & 2 != 0
        style.smooth_scroll = bits("smooth-scroll") != 0
        style.frame_latency = UInt8(truncatingIfNeeded: config["render-frame-latency"]) == 0 ? 1 : 2
        style.glass = windowBlurUsesGlass(Int16(truncatingIfNeeded: config["background-blur"]))

        let padding = UInt8(truncatingIfNeeded: config["window-padding-color"])
        var defaults = CellBatch()
        defaults.extend = padding != 0
        defaults.inspect_edges = padding == 1
        defaults.break_cursor = bits("font-shaping-break") & 1 != 0
        defaults.thicken = bits("font-thicken") != 0
        defaults.strength = UInt8(bits("font-thicken-strength"))
        defaults.bold = paintSource("bold-color")
        defaults.paint.selection = .init(foreground: paintSource("selection-foreground"), background: paintSource("selection-background"))
        defaults.paint.search = .init(foreground: paintSource("search-foreground"), background: paintSource("search-background"))
        defaults.paint.current_search = .init(foreground: paintSource("search-selected-foreground"), background: paintSource("search-selected-background"))
        defaults.paint.faint_alpha = UInt8(ceil(min(1, max(0, Double(bitPattern: config["faint-opacity"]))) * 255))
        defaults.paint.background_opacity_cells = bits("background-opacity-cells") != 0
        defaults.paint.background_opacity = opacity
        defaults.cursor.color = paintSource("cursor-color")
        defaults.cursor.text = paintSource("cursor-text")
        defaults.cursor.opacity = min(1, max(0, Double(bitPattern: config["cursor-opacity"])))
        style.defaults = defaults
        return style
    }
}

nonisolated extension PaneStyleUpdate {
    convenience init?(_ source: OptionGeneration) {
        let view = ConfigurationDisplay(config: source)
        guard let features = try? view.openTypeFeatures() else { return nil }
        self.init(compiled: view.renderOptions(), wallpaper: view.wallpaper(), features: features)
    }
}
