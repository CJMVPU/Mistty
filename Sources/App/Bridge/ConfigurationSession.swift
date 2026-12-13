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
    func slot<T>(_ name: StaticString, as type: T.Type) -> T {
        (config.bytes + field(name).input.offset).load(as: type)
    }

    private func argument(_ name: StaticString) -> LaunchArg {
        let value = atom(name)
        return .init(bytes: value.data, count: Int(value.bits))
    }

    func metadata(layout: OptionLayout, catalog: OptionCatalog) -> ConfigMetadata {
        let diagnostics = (config.bytes + layout.diagnostics).load(as: ConfigDiagnostics.self)
        return .init(diagnostics: diagnostics.entries, count: diagnostics.count,
                     sources: config.sources,
                     theme: config.themeDependent ? (config.dark ? 1 : 0) : -1,
                     fields: catalog.fields, field_count: catalog.count)
    }

    func gridDefaults() -> SessionGridDefaults {
        func color(_ value: UInt64) -> ConfigColor {
            .init(r: UInt8(truncatingIfNeeded: value >> 16), g: UInt8(truncatingIfNeeded: value >> 8), b: UInt8(truncatingIfNeeded: value))
        }
        var grid = SessionGridDefaults()
        grid.foreground = color(bits("foreground"))
        grid.background = color(bits("background"))
        let cursor = atom("cursor-color")
        grid.has_cursor = cursor.kind == ConfigurationAtomKind.color.rawValue
        if grid.has_cursor { grid.cursor = color(cursor.bits) }
        grid.cursor_style = slot("cursor-style", as: UInt8.self)
        let blink = atom("cursor-style-blink")
        grid.cursor_blink = blink.kind == ConfigurationAtomKind.empty.rawValue ? -1 : Int8(blink.bits)
        grid.image_budget = Int(bits("image-storage-limit"))
        let bytes = bits("scrollback-limit-bytes"), lines = bits("scrollback-limit-lines")
        grid.has_scrollback_bytes = bytes != .max
        grid.has_scrollback_lines = lines != .max
        grid.scrollback_bytes = grid.has_scrollback_bytes ? Int(bitPattern: UInt(bytes)) : 0
        grid.scrollback_lines = grid.has_scrollback_lines ? Int(bitPattern: UInt(lines)) : 0
        grid.scrollback_compression = bits("scrollback-compression") != 0
        let method = atom("grapheme-width-method")
        grid.grapheme_clusters = UnsafeBufferPointer(start: method.data, count: Int(method.bits)).elementsEqual("unicode".utf8)
        return grid
    }

    func palette(layout: OptionLayout, catalog: OptionCatalog,
                 grid: SessionGridDefaults) -> [UInt32]? {
        let count = 256
        let colors = (config.bytes + layout.palette_value).assumingMemoryBound(to: UInt32.self)
        let mask = (config.bytes + layout.palette_mask).assumingMemoryBound(to: UInt64.self)
        let generate = bits("palette-generate") != 0 && (0..<4).contains { mask[$0] != 0 }
        if !generate && memcmp(colors, catalog.default_palette, count * MemoryLayout<UInt32>.stride) == 0 { return nil }
        var values = Array(UnsafeBufferPointer(start: colors, count: count))
        if generate {
            func packed(_ color: ConfigColor) -> UInt32 { UInt32(color.r) | UInt32(color.g) << 8 | UInt32(color.b) << 16 }
            let harmonious = bits("palette-harmonious") != 0
            values.withUnsafeMutableBufferPointer {
                TerminalThemePalette.generate($0.baseAddress!, preserving: mask, background: packed(grid.background), foreground: packed(grid.foreground), harmonious: harmonious)
            }
        }
        guard !values.elementsEqual(UnsafeBufferPointer(start: catalog.default_palette, count: count)) else { return nil }
        return values
    }

    private func clipboardAccess(_ key: StaticString) -> UInt8 {
        let value = atom(key)
        let text = UnsafeBufferPointer(start: value.data, count: Int(value.bits))
        if text.elementsEqual("allow".utf8) { return SelectionAccess.allow.rawValue }
        if text.elementsEqual("ask".utf8) { return SelectionAccess.ask.rawValue }
        return SelectionAccess.deny.rawValue
    }

    func session(layout: OptionLayout, catalog: OptionCatalog,
                 selection: inout SessionSelectionPolicy) -> SessionDefaults {
        var result = SessionDefaults()
        result.grid = gridDefaults()
        func choice(_ key: StaticString) -> String {
            let value = atom(key)
            guard let data = value.data else { return "" }
            return String(bytes: UnsafeBufferPointer(start: data, count: Int(value.bits)), encoding: .utf8) ?? ""
        }
        let multiplier = slot("mouse-scroll-multiplier", as: ScrollMultiplier.self)
        selection.input = .init(capture: .init(rawValue: choice("mouse-shift-capture")) ?? .disabled,
            preview: .init(rawValue: choice("link-previews")) ?? .all,
            right: .init(rawValue: choice("right-click-action")) ?? .menu,
            middle: .init(rawValue: choice("middle-click-action")) ?? .primary,
            osc8: bits("link-osc8") != 0, urls: slot("link", as: Bool.self),
            hide: bits("mouse-hide-while-typing") != 0, reporting: bits("mouse-reporting") != 0,
            smooth: bits("smooth-scroll") != 0, precise: multiplier.precision, discrete: multiplier.discrete,
            keyboardLock: bits("vt-kam-allowed") != 0, clearOnTyping: bits("selection-clear-on-typing") != 0,
            followTyping: bits("scroll-to-bottom") & 1 != 0,
            desktopNotifications: bits("desktop-notifications") != 0,
            hasTitle: slot("title", as: UnsafePointer<CChar>?.self) != nil,
            wordCharacters: config.boundaries.values)
        let destination = atom("copy-on-select")
        let name = String(bytes: UnsafeBufferPointer(start: destination.data, count: Int(destination.bits)), encoding: .utf8) ?? ""
        selection.destination = SessionSelectionPolicy.Destination(rawValue: name) ?? .none
        selection.promptClick = bits("cursor-click-to-move") != 0
        selection.repeatInterval = bits("click-repeat-interval") * 1_000_000
        selection.clearAfterCopy = bits("selection-clear-on-copy") != 0
        selection.rules.trim = bits("clipboard-trim-trailing-spaces") != 0
        for row in config.clipboardMappings {
            selection.rules.ranges.append(contentsOf: [row.first, row.last])
            selection.rules.replacements.append(.init(scalar: row.scalar, text: row.text))
        }
        let enquiry = argument("enquiry-response")
        result.enquiry = Array(UnsafeBufferPointer(start: enquiry.bytes, count: enquiry.count))
        result.clipboard_write_limit = Int(bitPattern: UInt(bits("clipboard-write-limit-bytes")))
        result.scroll_on_output = bits("scroll-to-bottom") & 2 != 0
        let format = argument("osc-color-report-format")
        let depth = UnsafeBufferPointer(start: format.bytes, count: format.count)
        result.color_depth = depth.elementsEqual("16-bit".utf8) ? 16 : depth.elementsEqual("8-bit".utf8) ? 8 : 0
        let close = slot("confirm-close-surface", as: Int32.self)
        let option = slot("macos-option-as-alt", as: UInt32.self)
        result.policy = .init(remaps: slot("key-remap", as: ConfigKeyRemaps.self),
                              option_as_alt: UInt8(min(option, 4)), confirm_always: close == 2, confirm_away_from_prompt: close == 1,
                              title_report: slot("title-report", as: Bool.self),
                              protect_paste: slot("clipboard-paste-protection", as: Bool.self),
                              trust_bracketed_paste: slot("clipboard-paste-bracketed-safe", as: Bool.self),
                              clipboard_read: clipboardAccess("clipboard-read"), clipboard_write: clipboardAccess("clipboard-write"))
        result.grid.palette = palette(layout: layout, catalog: catalog, grid: result.grid)
        result.environment = config.environment.entries
        result.inputs = config.inputs.rows.map(\.input)
        let horizontal = bits("window-padding-x"), vertical = bits("window-padding-y")
        result.layout.padding = .init(top: UInt32(truncatingIfNeeded: vertical), bottom: UInt32(vertical >> 32),
                                      right: UInt32(horizontal >> 32), left: UInt32(truncatingIfNeeded: horizontal))
        result.layout.points = Float(bitPattern: UInt32(bits("font-size")))
        result.layout.columns = UInt32(bits("window-width"))
        result.layout.rows = UInt32(bits("window-height"))
        result.layout.balance = slot("window-padding-balance", as: UInt8.self)
        result.term = argument("term")
        if bits("render-trace") != 0 { result.trace_directory = argument("render-trace-directory") }
        result.shell_integration = slot("shell-integration", as: Int32.self)
        result.shell_features = UInt8(bits("shell-integration-features"))
        result.cursor_blink = result.grid.cursor_blink != 0
        result.command = slot("command", as: LaunchCommand.self)
        result.initial_command = slot("initial-command", as: LaunchCommand.self)
        let directory = slot("working-directory", as: ConfigDirectory.self).path
        result.directory = directory.bytes
        result.directory_len = directory.count
        result.wait_after_command = bits("wait-after-command") != 0
        return result
    }
}
