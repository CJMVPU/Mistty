import Darwin

nonisolated struct SessionInputPolicy {
    enum Capture: String { case never, always, enabled = "true", disabled = "false" }
    enum Preview: String { case all = "true", none = "false", osc8 }
    enum Right: String { case ignore, paste, copy, copyOrPaste = "copy-or-paste", menu = "context-menu" }
    enum Middle: String { case primary = "primary-paste", clipboard = "clipboard-paste", ignore }
    var capture = Capture.disabled
    var preview = Preview.all
    var right = Right.menu
    var middle = Middle.primary
    var osc8 = true
    var urls = true
    var hide = false
    var reporting = true
    var smooth = false
    var precise = 1.0
    var discrete = 3.0
    var keyboardLock = false
    var clearOnTyping = true
    var followTyping = true
    var desktopNotifications = true
    var hasTitle = false
    var wordCharacters: [UInt32] = []
}

nonisolated struct SessionSelectionPolicy {
    var input = SessionInputPolicy()
    enum Destination: String { case none, primary, clipboard, both }
    var destination = Destination.none
    var rules = TerminalCopyRules()
    var clearAfterCopy = false
    var promptClick = true
    var repeatInterval: UInt64 = 0
}

nonisolated enum SelectionAccess: UInt8 { case deny, allow, ask }

nonisolated extension ConfigurationDisplay {
    func metadata() -> ConfigMetadata {
        .init(diagnostics: config.diagnostics, sources: config.sources,
              theme: config.themeDependent ? (config.dark ? 1 : 0) : -1)
    }

    func gridDefaults() -> SessionGridDefaults {
        func color(_ value: UInt64) -> ConfigColor {
            .init(r: UInt8(truncatingIfNeeded: value >> 16), g: UInt8(truncatingIfNeeded: value >> 8), b: UInt8(truncatingIfNeeded: value))
        }
        var grid = SessionGridDefaults()
        grid.foreground = color(bits("foreground"))
        grid.background = color(bits("background"))
        let cursor = atom("cursor-color")
        grid.has_cursor = cursor.kind == .color
        if grid.has_cursor { grid.cursor = color(cursor.bits) }
        grid.cursor_style = UInt8(truncatingIfNeeded: config["cursor-style"])
        let blink = atom("cursor-style-blink")
        grid.cursor_blink = blink.kind == .empty ? -1 : Int8(blink.bits)
        grid.image_budget = Int(bits("image-storage-limit"))
        let bytes = bits("scrollback-limit-bytes"), lines = bits("scrollback-limit-lines")
        grid.has_scrollback_bytes = bytes != .max
        grid.has_scrollback_lines = lines != .max
        grid.scrollback_bytes = grid.has_scrollback_bytes ? Int(bitPattern: UInt(bytes)) : 0
        grid.scrollback_lines = grid.has_scrollback_lines ? Int(bitPattern: UInt(lines)) : 0
        grid.scrollback_compression = bits("scrollback-compression") != 0
        let method = atom("grapheme-width-method")
        grid.grapheme_clusters = method.data.elementsEqual("unicode".utf8)
        return grid
    }

    func palette(grid: SessionGridDefaults) -> [UInt32]? {
        let mask = config.palette.mask
        guard mask.contains(where: { $0 != 0 }) else { return nil }
        let generate = bits("palette-generate") != 0
        var values = config.palette.colors
        if generate {
            func packed(_ color: ConfigColor) -> UInt32 { UInt32(color.r) | UInt32(color.g) << 8 | UInt32(color.b) << 16 }
            let harmonious = bits("palette-harmonious") != 0
            values.withUnsafeMutableBufferPointer {
                TerminalThemePalette.generate($0.baseAddress!, preserving: mask, background: packed(grid.background), foreground: packed(grid.foreground), harmonious: harmonious)
            }
        }
        guard values != ConfigurationPalette.defaults else { return nil }
        return values
    }

    private func clipboardAccess(_ key: String) -> UInt8 {
        let value = atom(key)
        let text = value.data
        if text.elementsEqual("allow".utf8) { return SelectionAccess.allow.rawValue }
        if text.elementsEqual("ask".utf8) { return SelectionAccess.ask.rawValue }
        return SelectionAccess.deny.rawValue
    }

    func session(selection: inout SessionSelectionPolicy) -> SessionDefaults {
        var result = SessionDefaults()
        result.grid = gridDefaults()
        func choice(_ key: String) -> String { configurationString(atom(key).data) }
        let multiplier = config.scrollMultiplier
        selection.input = .init(capture: .init(rawValue: choice("mouse-shift-capture")) ?? .disabled,
            preview: .init(rawValue: choice("link-previews")) ?? .all,
            right: .init(rawValue: choice("right-click-action")) ?? .menu,
            middle: .init(rawValue: choice("middle-click-action")) ?? .primary,
            osc8: bits("link-osc8") != 0, urls: config.links,
            hide: bits("mouse-hide-while-typing") != 0, reporting: bits("mouse-reporting") != 0,
            smooth: bits("smooth-scroll") != 0, precise: multiplier.precision, discrete: multiplier.discrete,
            keyboardLock: bits("vt-kam-allowed") != 0, clearOnTyping: bits("selection-clear-on-typing") != 0,
            followTyping: bits("scroll-to-bottom") & 1 != 0,
            desktopNotifications: bits("desktop-notifications") != 0,
            hasTitle: atom("title").kind == .text,
            wordCharacters: config.boundaries.values)
        let destination = atom("copy-on-select")
        let name = configurationString(destination.data)
        selection.destination = SessionSelectionPolicy.Destination(rawValue: name) ?? .none
        selection.promptClick = bits("cursor-click-to-move") != 0
        selection.repeatInterval = bits("click-repeat-interval") * 1_000_000
        selection.clearAfterCopy = bits("selection-clear-on-copy") != 0
        selection.rules.trim = bits("clipboard-trim-trailing-spaces") != 0
        for row in config.clipboardMappings {
            selection.rules.ranges.append(contentsOf: [row.first, row.last])
            selection.rules.replacements.append(.init(scalar: row.scalar, text: row.text))
        }
        result.enquiry = atom("enquiry-response").data
        result.clipboard_write_limit = Int(bitPattern: UInt(bits("clipboard-write-limit-bytes")))
        result.scroll_on_output = bits("scroll-to-bottom") & 2 != 0
        let depth = atom("osc-color-report-format").data
        result.color_depth = depth.elementsEqual("16-bit".utf8) ? 16 : depth.elementsEqual("8-bit".utf8) ? 8 : 0
        let close = Int32(truncatingIfNeeded: config["confirm-close-surface"])
        let option = UInt32(truncatingIfNeeded: config["macos-option-as-alt"])
        result.policy = .init(remaps: config.remaps,
                              option_as_alt: UInt8(min(option, 4)), confirm_always: close == 2, confirm_away_from_prompt: close == 1,
                              title_report: config["title-report"] != 0,
                              protect_paste: config["clipboard-paste-protection"] != 0,
                              trust_bracketed_paste: config["clipboard-paste-bracketed-safe"] != 0,
                              clipboard_read: clipboardAccess("clipboard-read"), clipboard_write: clipboardAccess("clipboard-write"))
        result.grid.palette = palette(grid: result.grid)
        result.environment = config.environment.entries
        result.inputs = config.inputs.rows.map(\.input)
        let horizontal = bits("window-padding-x"), vertical = bits("window-padding-y")
        result.layout.padding = .init(top: UInt32(truncatingIfNeeded: vertical), bottom: UInt32(vertical >> 32),
                                      right: UInt32(horizontal >> 32), left: UInt32(truncatingIfNeeded: horizontal))
        result.layout.points = Float(bitPattern: UInt32(bits("font-size")))
        result.layout.columns = UInt32(bits("window-width"))
        result.layout.rows = UInt32(bits("window-height"))
        result.layout.balance = UInt8(truncatingIfNeeded: config["window-padding-balance"])
        result.term = atom("term").data
        if bits("render-trace") != 0 { result.trace_directory = atom("render-trace-directory").data }
        result.shell_integration = Int32(truncatingIfNeeded: config["shell-integration"])
        result.shell_features = UInt8(bits("shell-integration-features"))
        result.cursor_blink = result.grid.cursor_blink != 0
        result.command = config.command
        result.initial_command = config.initialCommand
        result.directory = config.directory.path
        result.wait_after_command = bits("wait-after-command") != 0
        return result
    }
}
