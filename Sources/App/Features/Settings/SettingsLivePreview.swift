import AppKit
import CoreText

/// Renders sample terminal lines on Mistty's exact CoreText cell grid so the
/// preview matches the real terminal for both monospace and proportional fonts,
/// including fallback font chains, font-thicken, and cell metric adjustments.
private final class SettingsTerminalGridCanvas: NSView {
    struct Span {
        let text: String
        let color: NSColor
    }

    struct Snapshot {
        var fonts: [CTFont] = []
        var cellWidth: CGFloat = 8
        var cellHeight: CGFloat = 20
        var baselineFromBottom: CGFloat = 4
        var thicken: Bool = true
        var cursorStyle: String = "block"
        var cursorColor: NSColor = .white
        var background: NSColor = .black
        var lines: [[Span]] = []
    }

    var snapshot = Snapshot() {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    override var isFlipped: Bool { false }

    override var intrinsicContentSize: NSSize {
        let rows = max(1, snapshot.lines.count)
        let height = CGFloat(rows) * snapshot.cellHeight + 22
        return NSSize(width: NSView.noIntrinsicMetric, height: max(84, height))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext,
              let primary = snapshot.fonts.first else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }

        ctx.setAllowsFontSmoothing(true)
        ctx.setShouldSmoothFonts(snapshot.thicken)
        ctx.setAllowsFontSubpixelPositioning(true)
        ctx.setShouldSubpixelPositionFonts(true)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        let padX: CGFloat = 14
        let padTop: CGFloat = 11
        let cellW = max(1, snapshot.cellWidth)
        let cellH = max(1, snapshot.cellHeight)
        let maxCols = max(1, Int((bounds.width - padX * 2) / cellW))
        let lastRow = snapshot.lines.count - 1

        for (rowIndex, spans) in snapshot.lines.enumerated() {
            let rowBottomY = bounds.height - padTop - CGFloat(rowIndex + 1) * cellH
            var col = 0
            for span in spans {
                for scalar in span.text.unicodeScalars {
                    let cols = Self.isWide(scalar) ? 2 : 1
                    guard col + cols <= maxCols else { break }
                    let cellX = padX + CGFloat(col) * cellW
                    if scalar != " " {
                        drawScalar(scalar, at: CGPoint(x: cellX, y: rowBottomY + snapshot.baselineFromBottom),
                                   primary: primary, color: span.color, in: ctx)
                    }
                    col += cols
                }
            }
            if rowIndex == lastRow, col < maxCols {
                drawCursor(at: CGRect(x: padX + CGFloat(col) * cellW, y: rowBottomY, width: cellW, height: cellH), in: ctx)
            }
        }
    }

    private func drawScalar(_ scalar: Unicode.Scalar, at point: CGPoint, primary: CTFont, color: NSColor, in ctx: CGContext) {
        var units = Array(String(scalar).utf16)
        var glyph: CGGlyph = 0
        var chosen: CTFont?
        for font in snapshot.fonts {
            if CTFontGetGlyphsForCharacters(font, &units, &glyph, units.count), glyph != 0 {
                chosen = font
                break
            }
        }
        if chosen == nil {
            let text = String(scalar) as CFString
            let fallback = CTFontCreateForString(primary, text, CFRange(location: 0, length: CFStringGetLength(text)))
            if CTFontGetGlyphsForCharacters(fallback, &units, &glyph, units.count), glyph != 0 {
                chosen = fallback
            }
        }
        guard let font = chosen, glyph != 0 else { return }
        ctx.textMatrix = .identity
        ctx.setFillColor(color.cgColor)
        var pos = point
        CTFontDrawGlyphs(font, &glyph, &pos, 1, ctx)
    }

    private func drawCursor(at rect: CGRect, in ctx: CGContext) {
        ctx.setFillColor(snapshot.cursorColor.cgColor)
        switch snapshot.cursorStyle {
        case "bar":
            ctx.fill(CGRect(x: rect.minX, y: rect.minY + 1, width: 2, height: max(2, rect.height - 2)))
        case "underline":
            ctx.fill(CGRect(x: rect.minX, y: rect.minY + 1, width: rect.width, height: 2))
        default:
            ctx.fill(CGRect(x: rect.minX, y: rect.minY + 1, width: rect.width, height: max(2, rect.height - 2)))
        }
    }

    private static func isWide(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (0x1100...0x115F).contains(v)
            || (0x2E80...0xA4CF).contains(v)
            || (0xAC00...0xD7A3).contains(v)
            || (0xF900...0xFAFF).contains(v)
            || (0xFE10...0xFE6F).contains(v)
            || (0xFF00...0xFF60).contains(v)
            || (0xFFE0...0xFFE6).contains(v)
            || (0x20000...0x2FFFD).contains(v)
    }
}

/// Interactive terminal preview card shown at the top of Appearance settings.
/// Renders on Mistty's exact CoreText cell grid so proportional fonts, fallbacks,
/// font-size, theme colors, opacity, and cursor style match the real terminal.
final class SettingsLivePreview: NSView {
    private let backdrop = NSView()
    private let terminalCard = NSView()
    private let titleLabel = settingsLabel("mistty — zsh", muted: true, font: NSFont.systemFont(ofSize: 11.5, weight: .medium))
    private let paletteStack = NSStackView()
    private var swatches: [NSView] = []
    private let gridCanvas = SettingsTerminalGridCanvas()
    private let captionLabel = settingsLabel("", muted: true, font: SettingsTypography.caption)
    private var lastThemeSignature = ""
    private var resolvedBackground: NSColor = NSColor(srgbRed: 0.095, green: 0.102, blue: 0.122, alpha: 1)
    private var resolvedForeground: NSColor = NSColor(srgbRed: 0.90, green: 0.91, blue: 0.94, alpha: 1)
    private var resolvedCursor: NSColor = NSColor(srgbRed: 0.49, green: 0.91, blue: 0.53, alpha: 1)
    private var resolvedPalette: [NSColor] = [
        NSColor(srgbRed: 0.16, green: 0.17, blue: 0.20, alpha: 1),
        NSColor(srgbRed: 0.88, green: 0.42, blue: 0.46, alpha: 1),
        NSColor(srgbRed: 0.60, green: 0.76, blue: 0.47, alpha: 1),
        NSColor(srgbRed: 0.90, green: 0.75, blue: 0.48, alpha: 1),
        NSColor(srgbRed: 0.38, green: 0.69, blue: 0.94, alpha: 1),
        NSColor(srgbRed: 0.78, green: 0.47, blue: 0.87, alpha: 1),
        NSColor(srgbRed: 0.34, green: 0.71, blue: 0.76, alpha: 1),
        NSColor(srgbRed: 0.67, green: 0.70, blue: 0.75, alpha: 1)
    ]

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        buildLayout()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func buildLayout() {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        backdrop.wantsLayer = true
        backdrop.layer?.cornerRadius = 12
        backdrop.layer?.cornerCurve = .continuous
        backdrop.layer?.borderWidth = 1
        backdrop.translatesAutoresizingMaskIntoConstraints = false

        terminalCard.wantsLayer = true
        terminalCard.layer?.cornerRadius = 9
        terminalCard.layer?.cornerCurve = .continuous
        terminalCard.layer?.borderWidth = 1
        terminalCard.layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor
        terminalCard.translatesAutoresizingMaskIntoConstraints = false
        backdrop.addSubview(terminalCard)
        NSLayoutConstraint.activate([
            terminalCard.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor, constant: 12),
            terminalCard.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor, constant: -12),
            terminalCard.topAnchor.constraint(equalTo: backdrop.topAnchor, constant: 12),
            terminalCard.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor, constant: -12)
        ])

        let cardStack = NSStackView()
        cardStack.orientation = .vertical
        cardStack.alignment = .leading
        cardStack.spacing = 0
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        terminalCard.addSubview(cardStack)
        NSLayoutConstraint.activate([
            cardStack.leadingAnchor.constraint(equalTo: terminalCard.leadingAnchor),
            cardStack.trailingAnchor.constraint(equalTo: terminalCard.trailingAnchor),
            cardStack.topAnchor.constraint(equalTo: terminalCard.topAnchor),
            cardStack.bottomAnchor.constraint(equalTo: terminalCard.bottomAnchor)
        ])

        let titlebar = NSStackView()
        titlebar.orientation = .horizontal
        titlebar.alignment = .centerY
        titlebar.spacing = 6
        titlebar.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 7, right: 12)
        for dotColor in [
            NSColor(srgbRed: 1.0, green: 0.37, blue: 0.34, alpha: 0.9),
            NSColor(srgbRed: 0.996, green: 0.737, blue: 0.18, alpha: 0.9),
            NSColor(srgbRed: 0.157, green: 0.784, blue: 0.25, alpha: 0.9)
        ] {
            let dot = NSView()
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 4.5
            dot.layer?.backgroundColor = dotColor.cgColor
            dot.widthAnchor.constraint(equalToConstant: 9).isActive = true
            dot.heightAnchor.constraint(equalToConstant: 9).isActive = true
            titlebar.addArrangedSubview(dot)
        }
        let gap = NSView()
        gap.widthAnchor.constraint(equalToConstant: 4).isActive = true
        titlebar.addArrangedSubview(gap)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titlebar.addArrangedSubview(titleLabel)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        titlebar.addArrangedSubview(spacer)

        paletteStack.orientation = .horizontal
        paletteStack.spacing = 4
        for color in resolvedPalette {
            let swatch = NSView()
            swatch.wantsLayer = true
            swatch.layer?.cornerRadius = 2.5
            swatch.layer?.backgroundColor = color.cgColor
            swatch.widthAnchor.constraint(equalToConstant: 12).isActive = true
            swatch.heightAnchor.constraint(equalToConstant: 8).isActive = true
            paletteStack.addArrangedSubview(swatch)
            swatches.append(swatch)
        }
        titlebar.addArrangedSubview(paletteStack)
        cardStack.addArrangedSubview(titlebar)
        titlebar.widthAnchor.constraint(equalTo: cardStack.widthAnchor).isActive = true

        let rule = NSView()
        rule.wantsLayer = true
        rule.layer?.backgroundColor = NSColor.gray.withAlphaComponent(0.22).cgColor
        rule.heightAnchor.constraint(equalToConstant: 1).isActive = true
        cardStack.addArrangedSubview(rule)
        rule.widthAnchor.constraint(equalTo: cardStack.widthAnchor).isActive = true

        gridCanvas.translatesAutoresizingMaskIntoConstraints = false
        cardStack.addArrangedSubview(gridCanvas)
        gridCanvas.widthAnchor.constraint(equalTo: cardStack.widthAnchor).isActive = true

        stack.addArrangedSubview(backdrop)
        backdrop.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        captionLabel.maximumNumberOfLines = 1
        captionLabel.lineBreakMode = .byTruncatingTail
        stack.addArrangedSubview(captionLabel)
        captionLabel.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        setAccessibilityIdentifier("settings.appearance.preview")
        updateBackdropAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackdropAppearance()
    }

    private func updateBackdropAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let tint = isDark
                ? NSColor(srgbRed: 0.16, green: 0.21, blue: 0.30, alpha: 0.55)
                : NSColor(srgbRed: 0.80, green: 0.85, blue: 0.94, alpha: 0.72)
            let border = isDark
                ? NSColor.white.withAlphaComponent(0.10)
                : NSColor.black.withAlphaComponent(0.08)
            backdrop.layer?.backgroundColor = tint.cgColor
            backdrop.layer?.borderColor = border.cgColor
        }
    }

    /// Returns whether the chosen primary font family is monospace.
    /// Unknown/uninstalled families return `true` to avoid false-positive warnings while typing.
    static func isMonospaceFamily(_ family: String) -> Bool {
        let trimmed = family.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || CoreTextFontRegistry.isBundled(family: trimmed, style: nil) { return true }
        let descriptor = NSFontDescriptor(fontAttributes: [.family: trimmed])
        guard let font = NSFont(descriptor: descriptor, size: 16),
              font.familyName?.caseInsensitiveCompare(trimmed) == .orderedSame else { return true }
        let ctFont = font as CTFont
        if CTFontGetSymbolicTraits(ctFont).contains(.traitMonoSpace) { return true }
        var chars: [UniChar] = [0x69, 0x6C, 0x4D, 0x57] // i, l, M, W
        var glyphs = [CGGlyph](repeating: 0, count: chars.count)
        guard CTFontGetGlyphsForCharacters(ctFont, &chars, &glyphs, chars.count),
              glyphs.allSatisfy({ $0 != 0 }) else { return true }
        var advances = [CGSize](repeating: .zero, count: chars.count)
        _ = CTFontGetAdvancesForGlyphs(ctFont, .horizontal, &glyphs, &advances, chars.count)
        return abs(advances[0].width - advances[3].width) < 0.5
            && abs(advances[1].width - advances[2].width) < 0.5
    }

    func update(context: [String: String]) {
        let families = (context["font-family"] ?? "")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let primaryFamily = families.first ?? SettingsFontPicker.bundledFamily
        let styleRaw = context["font-style"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "default"
        let styleLabel = styleRaw.isEmpty || styleRaw.lowercased() == "default" ? "Auto" : styleRaw
        let sizeValue = Double(context["font-size"] ?? "") ?? 16
        let previewSize = CGFloat(min(22, max(11, sizeValue)))
        let opacityValue = min(1, max(0.35, Double(context["background-opacity"] ?? "") ?? 1))
        let cursorStyle = (context["cursor-style"] ?? "block").trimmingCharacters(in: .whitespacesAndNewlines)
        let thicken = (context["font-thicken"] ?? "true").lowercased() != "false"
        let cols = context["window-width"] ?? "157"
        let rows = context["window-height"] ?? "43"
        let themeRaw = context["theme"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let themeSignature = "\(themeRaw)|\(context["background"] ?? "")|\(context["foreground"] ?? "")|\(context["cursor-color"] ?? "")"
        if themeSignature != lastThemeSignature {
            lastThemeSignature = themeSignature
            resolveThemeColors(theme: themeRaw, context: context)
        }

        terminalCard.layer?.backgroundColor = resolvedBackground.withAlphaComponent(CGFloat(opacityValue)).cgColor
        titleLabel.stringValue = "mistty — zsh — \(cols)×\(rows)"
        titleLabel.textColor = resolvedForeground.withAlphaComponent(0.55)
        for (index, swatch) in swatches.enumerated() where resolvedPalette.indices.contains(index) {
            swatch.layer?.backgroundColor = resolvedPalette[index].cgColor
        }

        let orderedFamilies = families.isEmpty ? [SettingsFontPicker.bundledFamily] : families
        let resolvedFonts = orderedFamilies.map { resolvePreviewFont(family: $0, style: styleRaw, size: previewSize) }
            + [SettingsTypography.bundledFont(size: previewSize) as CTFont]
        let primary = resolvedFonts[0]
        var metrics = CoreTextFontMetrics.measure(primary).cellMetrics()
        applyMetricAdjustment(context["adjust-cell-width"], to: &metrics.cell_width)
        applyMetricAdjustment(context["adjust-cell-height"], to: &metrics.cell_height)

        gridCanvas.snapshot = SettingsTerminalGridCanvas.Snapshot(
            fonts: resolvedFonts,
            cellWidth: CGFloat(metrics.cell_width),
            cellHeight: CGFloat(metrics.cell_height),
            baselineFromBottom: CGFloat(metrics.cell_baseline),
            thicken: thicken,
            cursorStyle: cursorStyle,
            cursorColor: resolvedCursor,
            background: resolvedBackground,
            lines: sampleLines()
        )

        let themeName = themeRaw.isEmpty ? "Default Theme" : themeRaw
        let opacityPercent = Int((opacityValue * 100).rounded())
        captionLabel.stringValue = "Grid Preview  ·  \(primaryFamily) (\(styleLabel))  ·  \(Int(sizeValue.rounded())) pt  ·  cell \(metrics.cell_width)×\(metrics.cell_height)  ·  \(themeName) \(opacityPercent)%"
    }

    private func applyMetricAdjustment(_ raw: String?, to value: inout UInt32) {
        guard let raw else { return }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if trimmed.hasSuffix("%"), let pct = Double(trimmed.dropLast()) {
            let factor = max(0.1, 1.0 + pct / 100.0)
            value = max(1, UInt32((Double(value) * factor).rounded()))
        } else if let delta = Double(trimmed) {
            value = max(1, UInt32(max(1, (Double(value) + delta).rounded())))
        }
    }

    private func resolveThemeColors(theme: String, context: [String: String]) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let themeSelection = ThemeSelection.editor(theme)
        let activeTheme = themeSelection.paired ? (isDark ? themeSelection.dark : themeSelection.light) : themeSelection.light
        if !activeTheme.isEmpty, !activeTheme.contains("\n"),
           let config = TerminalRuntime.ConfigHandle.load(
               data: Data("theme = \(activeTheme)".utf8),
               source: URL(fileURLWithPath: "/settings-live-preview"),
               dark: isDark
           ), config.errors.isEmpty {
            resolvedBackground = SettingsScalarEditor.color(SettingsField.values(from: config.formattedEntry("background")).first ?? "") ?? resolvedBackground
            resolvedForeground = SettingsScalarEditor.color(SettingsField.values(from: config.formattedEntry("foreground")).first ?? "") ?? resolvedForeground
            if let cursorColor = SettingsScalarEditor.color(SettingsField.values(from: config.formattedEntry("cursor-color")).first ?? "") {
                resolvedCursor = cursorColor
            } else {
                resolvedCursor = resolvedForeground
            }
            let paletteLines = SettingsField.values(from: config.formattedEntry("palette"))
            var parsedPalette = resolvedPalette
            for line in paletteLines {
                let parts = line.split(separator: "=", maxSplits: 1)
                if parts.count == 2, let slot = Int(parts[0]), (0..<8).contains(slot),
                   let swatch = SettingsScalarEditor.color(String(parts[1])) {
                    parsedPalette[slot] = swatch
                }
            }
            resolvedPalette = parsedPalette
        }
        if let explicitBg = SettingsScalarEditor.color(context["background"] ?? "") {
            resolvedBackground = explicitBg
        }
        if let explicitFg = SettingsScalarEditor.color(context["foreground"] ?? "") {
            resolvedForeground = explicitFg
        }
        if let explicitCursor = SettingsScalarEditor.color(context["cursor-color"] ?? "") {
            resolvedCursor = explicitCursor
        }
    }

    private func resolvePreviewFont(family: String, style: String, size: CGFloat) -> CTFont {
        let explicitStyle = style.trimmingCharacters(in: .whitespacesAndNewlines)
        let wantsExplicit = !explicitStyle.isEmpty && explicitStyle.lowercased() != "default" && explicitStyle.lowercased() != "false"
        if CoreTextFontRegistry.isBundled(family: family, style: wantsExplicit ? explicitStyle : nil) {
            return SettingsTypography.bundledFont(size: size) as CTFont
        }
        if wantsExplicit {
            let descriptor = NSFontDescriptor(fontAttributes: [.family: family, .face: explicitStyle])
            if let matched = NSFont(descriptor: descriptor, size: size),
               matched.familyName?.caseInsensitiveCompare(family) == .orderedSame {
                return matched as CTFont
            }
        }
        let fallbackDescriptor = NSFontDescriptor(fontAttributes: [.family: family])
        if let matched = NSFont(descriptor: fallbackDescriptor, size: size),
           matched.familyName?.caseInsensitiveCompare(family) == .orderedSame {
            return matched as CTFont
        }
        return SettingsTypography.bundledFont(size: size) as CTFont
    }

    private func sampleLines() -> [[SettingsTerminalGridCanvas.Span]] {
        let green = resolvedPalette.indices.contains(2) ? resolvedPalette[2] : resolvedCursor
        let yellow = resolvedPalette.indices.contains(3) ? resolvedPalette[3] : resolvedForeground
        let blue = resolvedPalette.indices.contains(4) ? resolvedPalette[4] : resolvedForeground
        let magenta = resolvedPalette.indices.contains(5) ? resolvedPalette[5] : resolvedForeground
        let cyan = resolvedPalette.indices.contains(6) ? resolvedPalette[6] : resolvedForeground
        let muted = resolvedForeground.withAlphaComponent(0.55)
        return [
            [
                .init(text: "~/Mistty", color: green),
                .init(text: " on ", color: muted),
                .init(text: "main", color: magenta),
                .init(text: " ❯ ", color: muted),
                .init(text: "mistty", color: blue),
                .init(text: " +version", color: resolvedForeground)
            ],
            [
                .init(text: "Mistty · 中英文等宽混排预览 0123456789", color: cyan)
            ],
            [
                .init(text: "~/Mistty", color: green),
                .init(text: " ❯ ", color: muted),
                .init(text: "echo ", color: resolvedForeground),
                .init(text: "\"Hello, Mistty!\" ", color: yellow)
            ]
        ]
    }
}
