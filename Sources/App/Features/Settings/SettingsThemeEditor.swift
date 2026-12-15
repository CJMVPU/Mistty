import AppKit

/// Compact theme color chip showing a theme's background, foreground, and ANSI accent dots.
private final class ThemeSwatchChip: NSView {
    private let tagLabel = settingsLabel("", font: NSFont.systemFont(ofSize: 10.5, weight: .medium))
    private let sampleLabel = settingsLabel("Aa", font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .semibold))
    private var dots: [NSView] = []

    init(tag: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.separatorColor.cgColor
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 26).isActive = true

        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        tagLabel.stringValue = tag
        tagLabel.isHidden = tag.isEmpty
        row.addArrangedSubview(tagLabel)
        row.addArrangedSubview(sampleLabel)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        row.addArrangedSubview(spacer)

        for _ in 0..<6 {
            let dot = NSView()
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 3.5
            dot.widthAnchor.constraint(equalToConstant: 7).isActive = true
            dot.heightAnchor.constraint(equalToConstant: 7).isActive = true
            row.addArrangedSubview(dot)
            dots.append(dot)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func apply(tag: String, background: NSColor, foreground: NSColor, palette: [NSColor]) {
        tagLabel.stringValue = tag
        tagLabel.isHidden = tag.isEmpty
        tagLabel.textColor = foreground.withAlphaComponent(0.65)
        sampleLabel.textColor = foreground
        layer?.backgroundColor = background.cgColor
        for (index, dot) in dots.enumerated() {
            let color = palette.indices.contains(index + 1) ? palette[index + 1] : foreground.withAlphaComponent(0.45)
            dot.layer?.backgroundColor = color.cgColor
        }
    }

    func applyUnavailable(tag: String) {
        tagLabel.stringValue = tag.isEmpty ? "Preview unavailable" : "\(tag): unavailable"
        tagLabel.isHidden = false
        tagLabel.textColor = .secondaryLabelColor
        sampleLabel.textColor = .tertiaryLabelColor
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        dots.forEach { $0.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor }
    }
}

final class SettingsThemeEditor: SettingsValueEditor, NSComboBoxDelegate, NSComboBoxDataSource {
    private let changed: (String) -> Void
    private let mode = NSSegmentedControl(labels: ["Single", "Light and Dark"], trackingMode: .selectOne, target: nil, action: nil)
    private var combos: [SettingsComboBox] = []
    private var themeRows: [NSStackView] = []
    private let previewStrip = NSStackView()
    private let primaryChip = ThemeSwatchChip(tag: "")
    private let secondaryChip = ThemeSwatchChip(tag: "Dark")
    private var names: [String]
    private var filtered: [ObjectIdentifier: [String]] = [:]
    override var headingControl: NSControl? { mode }
    private var raw: String

    init(value: String, changed: @escaping (String) -> Void) {
        self.changed = changed
        raw = value
        names = SettingsThemeCatalog.shared.load()
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 8
        mode.font = SettingsTypography.control
        mode.focusRingType = .none
        mode.target = self
        mode.action = #selector(modeChanged)
        mode.setAccessibilityIdentifier("settings.theme.mode")
        let pair = ThemeSelection.editor(value)
        mode.selectedSegment = pair.paired ? 1 : 0
        controls.append(mode)
        for index in 0..<2 {
            let row = NSStackView()
            row.orientation = .horizontal
            row.spacing = 8
            let label = settingsLabel(index == 0 ? "Light" : "Dark", muted: true)
            label.widthAnchor.constraint(equalToConstant: 50).isActive = true
            row.addArrangedSubview(label)
            let combo = SettingsComboBox()
            combo.font = SettingsTypography.control
            combo.isEditable = true
            combo.completes = true
            combo.usesDataSource = true
            combo.dataSource = self
            combo.delegate = self
            combo.target = self
            combo.action = #selector(committed)
            combo.numberOfVisibleItems = 12
            combo.stringValue = index == 0 ? pair.0 : pair.1
            combo.placeholderString = "Auto"
            combo.heightAnchor.constraint(equalToConstant: 26).isActive = true
            combo.setAccessibilityIdentifier("settings.theme.\(index)")
            row.addArrangedSubview(combo)
            addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
            themeRows.append(row)
            combos.append(combo)
            controls.append(combo)
        }

        previewStrip.orientation = .horizontal
        previewStrip.distribution = .fillEqually
        previewStrip.spacing = 8
        previewStrip.addArrangedSubview(primaryChip)
        previewStrip.addArrangedSubview(secondaryChip)
        previewStrip.setAccessibilityIdentifier("settings.theme.preview")
        addArrangedSubview(previewStrip)
        previewStrip.widthAnchor.constraint(equalTo: widthAnchor).isActive = true

        updateVisibility()
        updatePreview()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    static func split(_ value: String) -> (String, String) {
        let selection = ThemeSelection.editor(value)
        return (selection.light, selection.dark)
    }

    override func refresh(context: [String: String]) {
        guard let value = context["theme"], value != raw, combos.allSatisfy({ $0.currentEditor() == nil }) else { return }
        raw = value
        let pair = ThemeSelection.editor(value)
        mode.selectedSegment = pair.paired ? 1 : 0
        combos[0].stringValue = pair.0
        combos[1].stringValue = pair.1
        updateVisibility()
        updatePreview()
    }

    private func updateVisibility() {
        let paired = mode.selectedSegment != 0
        themeRows[1].isHidden = !paired
        themeRows[0].arrangedSubviews.first?.isHidden = !paired
        secondaryChip.isHidden = !paired
    }

    private func publish() {
        raw = ThemeSelection.text(light: combos[0].stringValue, dark: combos[1].stringValue, paired: mode.selectedSegment != 0)
        changed(raw)
    }

    private func updatePreview() {
        let paired = mode.selectedSegment != 0
        let value = ThemeSelection.text(light: combos[0].stringValue, dark: combos[1].stringValue, paired: paired)
        if paired {
            applySwatch(to: primaryChip, value: value, dark: false, tag: "Light")
            applySwatch(to: secondaryChip, value: value, dark: true, tag: "Dark")
        } else {
            applySwatch(to: primaryChip, value: value, dark: false, tag: "")
        }
    }

    private func applySwatch(to chip: ThemeSwatchChip, value: String, dark: Bool, tag: String) {
        guard !value.contains("\n"),
              let config = TerminalRuntime.ConfigHandle.load(
                data: Data("theme = \(value)".utf8),
                source: URL(fileURLWithPath: "/settings-theme-preview"),
                dark: dark
              ), config.errors.isEmpty else {
            chip.applyUnavailable(tag: tag)
            return
        }
        let bg = SettingsScalarEditor.color(SettingsField.values(from: config.formattedEntry("background")).first ?? "") ?? .black
        let fg = SettingsScalarEditor.color(SettingsField.values(from: config.formattedEntry("foreground")).first ?? "") ?? .white
        var palette = [NSColor](repeating: fg.withAlphaComponent(0.45), count: 8)
        for line in SettingsField.values(from: config.formattedEntry("palette")) {
            let parts = line.split(separator: "=", maxSplits: 1)
            if parts.count == 2, let slot = Int(parts[0]), (0..<8).contains(slot),
               let color = SettingsScalarEditor.color(String(parts[1])) {
                palette[slot] = color
            }
        }
        chip.apply(tag: tag, background: bg, foreground: fg, palette: palette)
    }

    @objc private func modeChanged() { updateVisibility(); publish(); updatePreview() }
    @objc private func committed() { publish(); updatePreview() }
    func controlTextDidChange(_ notification: Notification) {
        guard let combo = notification.object as? NSComboBox else { return }
        filtered[ObjectIdentifier(combo)] = names.filter { $0.localizedCaseInsensitiveContains(combo.stringValue) }
        combo.reloadData()
        publish()
    }
    func controlTextDidEndEditing(_ notification: Notification) { updatePreview() }
    func comboBoxSelectionDidChange(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in self?.committed() }
    }
    func comboBoxWillPopUp(_ notification: Notification) {
        let updated = SettingsThemeCatalog.shared.load()
        if names != updated {
            names = updated
            filtered = [:]
            combos.forEach { $0.reloadData() }
        }
        guard let combo = notification.object as? NSComboBox else { return }
        if names.contains(combo.stringValue) { filtered[ObjectIdentifier(combo)] = nil; combo.reloadData() }
    }
    func numberOfItems(in comboBox: NSComboBox) -> Int { (filtered[ObjectIdentifier(comboBox)] ?? names).count }
    func comboBox(_ comboBox: NSComboBox, objectValueForItemAt index: Int) -> Any? {
        let items = filtered[ObjectIdentifier(comboBox)] ?? names
        return items.indices.contains(index) ? items[index] : nil
    }
    func comboBox(_ comboBox: NSComboBox, completedString string: String) -> String? {
        names.first { $0.lowercased().hasPrefix(string.lowercased()) }
    }
}
