import AppKit
import CoreText
import MachO

/// Typography and adaptive macOS surface helpers for the Settings window.
/// `font` remains pinned to the embedded LXGW WenKai Mono bytes for terminal
/// previews and diagnostic views, while native UI controls follow SF Pro.
@MainActor enum SettingsTypography {
    static let size: CGFloat = 16
    static let thicken = true
    static let strength: UInt8 = 255

    private static let bundledCGFont: CGFont = {
        var length: UInt = 0
        let image = #dsohandle.assumingMemoryBound(to: mach_header_64.self)
        guard let bytes = getsectiondata(image, "__TEXT", "__cg_defaultfont", &length), length > 1,
              let provider = CGDataProvider(data: Data(bytesNoCopy: bytes, count: Int(length), deallocator: .none) as CFData),
              let face = CGFont(provider) else { preconditionFailure("Missing bundled settings font") }
        return face
    }()

    static let font: NSFont = CTFontCreateWithGraphicsFont(bundledCGFont, size, nil, nil) as NSFont

    static func bundledFont(size: CGFloat) -> NSFont {
        CTFontCreateWithGraphicsFont(bundledCGFont, max(8, size), nil, nil) as NSFont
    }

    static let pageTitle = NSFont.systemFont(ofSize: 20, weight: .semibold)
    static let pageSubtitle = NSFont.systemFont(ofSize: 12, weight: .regular)
    static let sectionTitle = NSFont.systemFont(ofSize: 12, weight: .semibold)
    static let rowTitle = NSFont.systemFont(ofSize: 13, weight: .medium)
    static let rowDescription = NSFont.systemFont(ofSize: 11.5, weight: .regular)
    static let control = NSFont.systemFont(ofSize: 13, weight: .regular)
    static let sidebarItem = NSFont.systemFont(ofSize: 13, weight: .medium)
    static let caption = NSFont.systemFont(ofSize: 12, weight: .regular)
    static let monoControl = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)

    /// Match the CoreText thickening switch used by the terminal. At 255 the
    /// glyph coverage has full intensity; it is not an NSFont weight of 255.
    static func draw(_ body: () -> Void) {
        guard let context = NSGraphicsContext.current?.cgContext else { body(); return }
        context.saveGState()
        defer { context.restoreGState() }
        context.setAllowsFontSmoothing(true)
        context.setShouldSmoothFonts(thicken)
        context.setAllowsFontSubpixelPositioning(true)
        context.setShouldSubpixelPositionFonts(true)
        context.setAllowsFontSubpixelQuantization(false)
        context.setShouldSubpixelQuantizeFonts(false)
        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)
        context.setAlpha(CGFloat(strength) / 255)
        body()
    }
}

/// Adaptive rounded macOS grouped card surface (elevated white in Light mode,
/// translucent elevated layer in Dark mode) with hairline border.
final class SettingsCardView: NSView {
    private let radius: CGFloat

    init(cornerRadius: CGFloat = 12) {
        self.radius = cornerRadius
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        updateAppearance()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let fill = isDark
                ? NSColor.white.withAlphaComponent(0.055)
                : NSColor.controlBackgroundColor
            let stroke = isDark
                ? NSColor.white.withAlphaComponent(0.09)
                : NSColor.black.withAlphaComponent(0.08)
            layer?.backgroundColor = fill.cgColor
            layer?.borderColor = stroke.cgColor
        }
    }
}

final class SettingsTextCell: NSTextFieldCell {}

final class SettingsTextView: NSTextView {
    func configurePlainText() {
        focusRingType = .none
        isRichText = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticTextCompletionEnabled = false
        isContinuousSpellCheckingEnabled = false
        isGrammarCheckingEnabled = false
        writingToolsBehavior = .none
        allowsUndo = true
    }

    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }
}

final class SettingsButtonCell: NSButtonCell {}

final class SettingsButton: NSButton {
    var handler: () -> Void = {}

    init(_ title: String, handler: @escaping () -> Void) {
        super.init(frame: .zero)
        cell = SettingsButtonCell(textCell: title)
        self.title = title
        self.handler = handler
        font = SettingsTypography.control
        focusRingType = .none
        bezelStyle = .rounded
        target = self
        action = #selector(activate)
        setContentHuggingPriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    @objc private func activate() { handler() }
}

@MainActor func settingsLabel(_ text: String, muted: Bool = false, font: NSFont = SettingsTypography.control) -> NSTextField {
    let label = NSTextField(frame: .zero)
    label.cell = SettingsTextCell(textCell: text)
    label.stringValue = text
    label.font = font
    label.textColor = muted ? .secondaryLabelColor : .labelColor
    label.isEditable = false
    label.isSelectable = false
    label.isBordered = false
    label.drawsBackground = false
    label.maximumNumberOfLines = 0
    label.lineBreakMode = .byWordWrapping
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return label
}
