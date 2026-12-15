import AppKit

final class SettingsRow: NSStackView, NSTextFieldDelegate {
    private let field: SettingsField
    private let changed: (String) -> Void
    private let resetHandler: () -> Void
    private let errorLabel = settingsLabel("")
    private let modifiedDot = NSView()
    private var resetButton: SettingsButton!
    private var input: NSTextField?
    private var toggle: NSSwitch?
    private var stepper: NSStepper?
    private var slider: NSSlider?
    private var popup: NSPopUpButton?
    private var segments: NSSegmentedControl?
    private var fontPicker: SettingsFontPicker?
    private var valueEditor: SettingsValueEditor?
    private var isSliderField: Bool {
        field.key == "background-opacity" || field.key == "unfocused-split-opacity"
    }
    private var stepperRange: ClosedRange<Double>? {
        switch field.key {
        case "font-size": return 6...72
        case "window-width": return 20...400
        case "window-height": return 10...200
        default: return nil
        }
    }

    init(field: SettingsField, value: String, usesFontPreset: Bool = false, context: [String: String] = [:],
         listState: SettingsListEditor.State = SettingsListEditor.State(),
         presetSelected: @escaping (String) -> Void,
         resetRequested: @escaping () -> Void = {},
         changed: @escaping (String) -> Void) {
        self.field = field
        self.changed = changed
        self.resetHandler = resetRequested
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 6
        edgeInsets = NSEdgeInsets(top: 10, left: 16, bottom: 10, right: 16)
        let heading = NSStackView()
        heading.orientation = .horizontal
        heading.alignment = .centerY
        heading.spacing = 10
        let titleColumn = NSStackView()
        titleColumn.orientation = .vertical
        titleColumn.alignment = .leading
        titleColumn.spacing = 2
        let titleRow = NSStackView()
        titleRow.orientation = .horizontal
        titleRow.alignment = .centerY
        titleRow.spacing = 6

        modifiedDot.wantsLayer = true
        modifiedDot.layer?.cornerRadius = 3
        modifiedDot.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        modifiedDot.widthAnchor.constraint(equalToConstant: 6).isActive = true
        modifiedDot.heightAnchor.constraint(equalToConstant: 6).isActive = true
        modifiedDot.isHidden = true
        modifiedDot.toolTip = "Unsaved change"
        modifiedDot.setAccessibilityIdentifier("settings.\(field.key).modified")
        titleRow.addArrangedSubview(modifiedDot)

        let titleLabel = settingsLabel(field.title, font: SettingsTypography.rowTitle)
        titleRow.addArrangedSubview(titleLabel)
        if !field.help.isEmpty {
            let help = SettingsButton("?") {}
            help.bezelStyle = .helpButton
            help.controlSize = .small
            help.toolTip = field.help
            help.setAccessibilityLabel("Help for \(field.title)")
            help.handler = { [weak help] in
                guard let help else { return }
                let popover = NSPopover()
                popover.behavior = .transient
                let controller = NSViewController()
                let scroll = NSScrollView(frame: NSRect(x: 16, y: 16, width: 400, height: 180))
                scroll.hasVerticalScroller = true
                scroll.autohidesScrollers = true
                let text = SettingsTextView(frame: scroll.bounds)
                text.configurePlainText()
                text.font = SettingsTypography.control
                text.textColor = .labelColor
                text.string = field.help
                text.isEditable = false
                text.isVerticallyResizable = true
                text.autoresizingMask = [.width]
                text.textContainer?.widthTracksTextView = true
                text.drawsBackground = false
                scroll.drawsBackground = false
                scroll.documentView = text
                controller.view = NSView(frame: NSRect(x: 0, y: 0, width: 432, height: 212))
                controller.view.addSubview(scroll)
                popover.contentViewController = controller
                popover.show(relativeTo: help.bounds, of: help, preferredEdge: .maxY)
            }
            titleRow.addArrangedSubview(help)
        }
        resetButton = SettingsButton("") { [weak self] in self?.resetHandler() }
        resetButton.isBordered = false
        resetButton.image = NSImage(systemSymbolName: "arrow.counterclockwise", accessibilityDescription: "Reset to default")?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
        resetButton.contentTintColor = .secondaryLabelColor
        resetButton.toolTip = "Reset \(field.title) to default"
        resetButton.isHidden = true
        resetButton.setAccessibilityIdentifier("settings.\(field.key).reset")
        resetButton.setAccessibilityLabel("Reset \(field.title) to default")
        titleRow.addArrangedSubview(resetButton)

        titleColumn.addArrangedSubview(titleRow)
        if let summary = Self.shortDescription(for: field.help) {
            let desc = settingsLabel(summary, muted: true, font: SettingsTypography.rowDescription)
            desc.maximumNumberOfLines = 1
            desc.lineBreakMode = .byTruncatingTail
            titleColumn.addArrangedSubview(desc)
        }
        heading.addArrangedSubview(titleColumn)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        heading.addArrangedSubview(spacer)
        addArrangedSubview(heading)

        if field.isFontFamily {
            let picker = SettingsFontPicker(field: field, value: value, usesPreset: usesFontPreset,
                                            changed: changed, presetSelected: presetSelected)
            addArrangedSubview(picker)
            fontPicker = picker
        } else if let editor = Self.makeEditor(field, value: value, context: context, listState: listState, changed: changed) {
            valueEditor = editor
            if let control = editor.headingControl { heading.addArrangedSubview(control) }
            if field.presentation.inline {
                heading.addArrangedSubview(editor)
                editor.widthAnchor.constraint(lessThanOrEqualToConstant: 330).isActive = true
                editor.setContentCompressionResistancePriority(.required, for: .horizontal)
            } else {
                addArrangedSubview(editor)
            }
        } else if !field.choices.isEmpty {
            let values = field.choiceValues
            let effective = value.isEmpty ? field.defaultValue : value
            if values == ["true", "false"] || values == ["false", "true"] {
                let toggle = NSSwitch()
                toggle.controlSize = .small
                toggle.focusRingType = .none
                toggle.state = effective == "true" ? .on : .off
                toggle.target = self
                toggle.action = #selector(toggleChanged)
                toggle.setAccessibilityIdentifier("settings.\(field.key)")
                toggle.setAccessibilityLabel(field.title)
                heading.addArrangedSubview(toggle)
                self.toggle = toggle
            } else if values.count <= 4 {
                let segments = NSSegmentedControl(labels: values.map(SettingsField.choiceTitle), trackingMode: .selectOne,
                                                  target: self, action: #selector(segmentChanged))
                segments.focusRingType = .none
                segments.font = SettingsTypography.control
                segments.selectedSegment = values.firstIndex(of: effective) ?? -1
                segments.setContentCompressionResistancePriority(.required, for: .horizontal)
                segments.setContentHuggingPriority(.required, for: .horizontal)
                segments.setAccessibilityIdentifier("settings.\(field.key)")
                heading.addArrangedSubview(segments)
                self.segments = segments
            } else {
                let popup = NSPopUpButton(frame: .zero, pullsDown: false)
                popup.focusRingType = .none
                popup.font = SettingsTypography.control
                popup.menu?.font = SettingsTypography.control
                for choice in values {
                    popup.addItem(withTitle: SettingsField.choiceTitle(choice))
                    popup.lastItem?.representedObject = choice
                }
                if !values.contains(effective) {
                    popup.addItem(withTitle: effective)
                    popup.lastItem?.representedObject = effective
                }
                popup.selectItem(at: values.firstIndex(of: effective) ?? popup.numberOfItems - 1)
                popup.target = self
                popup.action = #selector(choiceChanged)
                popup.setAccessibilityIdentifier("settings.\(field.key)")
                heading.addArrangedSubview(popup)
                popup.widthAnchor.constraint(lessThanOrEqualToConstant: 280).isActive = true
                self.popup = popup
            }
        } else {
            let input = settingsInput(value, id: "settings.\(field.key)", delegate: self)
            input.placeholderString = field.defaultValue.isEmpty ? "Auto" : field.defaultValue
            if isSliderField {
                let slider = NSSlider(value: Double(value) ?? Double(field.defaultValue) ?? 1.0,
                                      minValue: 0, maxValue: 1, target: self, action: #selector(sliderChanged))
                slider.isContinuous = true
                slider.controlSize = .small
                slider.focusRingType = .none
                slider.widthAnchor.constraint(equalToConstant: 116).isActive = true
                slider.setAccessibilityIdentifier("settings.\(field.key).slider")
                heading.addArrangedSubview(slider)
                self.slider = slider
                input.widthAnchor.constraint(equalToConstant: 66).isActive = true
                input.setContentCompressionResistancePriority(.required, for: .horizontal)
                heading.addArrangedSubview(input)
            } else if let range = stepperRange {
                input.widthAnchor.constraint(equalToConstant: 78).isActive = true
                input.setContentCompressionResistancePriority(.required, for: .horizontal)
                heading.addArrangedSubview(input)
                let stepper = NSStepper()
                stepper.minValue = range.lowerBound
                stepper.maxValue = range.upperBound
                stepper.increment = 1
                stepper.valueWraps = false
                stepper.controlSize = .small
                stepper.focusRingType = .none
                stepper.doubleValue = Double(value) ?? Double(field.defaultValue) ?? range.lowerBound
                stepper.target = self
                stepper.action = #selector(stepperChanged)
                stepper.setAccessibilityIdentifier("settings.\(field.key).stepper")
                heading.addArrangedSubview(stepper)
                self.stepper = stepper
                if let unit = field.unitLabel { heading.addArrangedSubview(settingsLabel(unit, muted: true)) }
            } else if let width = field.presentation.width {
                input.widthAnchor.constraint(equalToConstant: width).isActive = true
                input.setContentCompressionResistancePriority(.required, for: .horizontal)
                heading.addArrangedSubview(input)
                if let unit = field.unitLabel { heading.addArrangedSubview(settingsLabel(unit, muted: true)) }
            } else {
                addArrangedSubview(input)
            }
            self.input = input
        }
        errorLabel.font = SettingsTypography.caption
        errorLabel.textColor = .systemRed
        errorLabel.isHidden = true
        addArrangedSubview(errorLabel)
        for view in arrangedSubviews {
            view.widthAnchor.constraint(equalTo: widthAnchor, constant: -32).isActive = true
        }
    }

    private static func shortDescription(for help: String) -> String? {
        let firstLine = help
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty && !$0.hasPrefix("```") && !$0.hasPrefix("-") && !$0.hasPrefix("*") }
        guard let line = firstLine else { return nil }
        if let dot = line.range(of: ". ") {
            return String(line[..<dot.upperBound]).trimmingCharacters(in: .whitespaces)
        }
        return line.count > 120 ? String(line.prefix(117)) + "…" : line
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func choiceChanged() {
        changed(popup?.selectedItem?.representedObject as? String ?? "")
    }

    @objc private func toggleChanged() {
        changed(toggle?.state == .on ? "true" : "false")
    }

    @objc private func segmentChanged() {
        guard let index = segments?.selectedSegment, field.choiceValues.indices.contains(index) else { return }
        changed(field.choiceValues[index])
    }

    @objc private func stepperChanged() {
        guard let stepper else { return }
        let formatted = String(Int(stepper.doubleValue.rounded()))
        input?.stringValue = formatted
        changed(formatted)
    }

    @objc private func sliderChanged() {
        guard let slider else { return }
        let snapped = (slider.doubleValue * 100).rounded() / 100
        let formatted = snapped == 1 ? "1" : snapped == 0 ? "0" : String(format: "%.2f", snapped)
        input?.stringValue = formatted
        changed(formatted)
    }

    func controlTextDidChange(_ obj: Notification) {
        let value = input?.stringValue ?? ""
        if let numeric = Double(value) {
            stepper?.doubleValue = numeric
            slider?.doubleValue = min(1, max(0, numeric))
        }
        changed(value)
    }

    func refresh(context: [String: String], preset: Bool) {
        let value = context[field.key] ?? field.defaultValue
        fontPicker?.refresh(value: value, preset: preset)
        valueEditor?.refresh(context: context)
        if input?.currentEditor() == nil { input?.stringValue = value }
        if let numeric = Double(value) {
            stepper?.doubleValue = numeric
            slider?.doubleValue = min(1, max(0, numeric))
        }
        let effective = value.isEmpty ? field.defaultValue : value
        toggle?.state = effective == "true" ? .on : .off
        if let index = field.choiceValues.firstIndex(of: effective) {
            segments?.selectedSegment = index
            popup?.selectItem(at: index)
        }
    }

    func updateBadges(unsaved: Bool, customized: Bool, enabled: Bool) {
        modifiedDot.isHidden = !unsaved
        resetButton.isHidden = !customized
        resetButton.isEnabled = enabled
    }

    private static func makeEditor(_ field: SettingsField, value: String, context: [String: String], listState: SettingsListEditor.State,
                                   changed: @escaping (String) -> Void) -> SettingsValueEditor? {
        switch field.presentation.editor {
        case .flags: return SettingsFlagsEditor(field: field, value: value, changed: changed)
        case .theme: return SettingsThemeEditor(value: value, changed: changed)
        case .fontStyle, .color, .path: return SettingsScalarEditor(field: field, value: value, context: context, changed: changed)
        case .duration, .limit, .quickSize, .blur: return SettingsMeasureEditor(field: field, value: value, changed: changed)
        case .list: return SettingsListEditor(field: field, value: value, state: listState, changed: changed)
        case .scalar, .fontFamily: return nil
        }
    }

    func showError(_ error: String?, enabled: Bool) {
        errorLabel.stringValue = error ?? ""
        errorLabel.isHidden = error == nil
        input?.isEnabled = enabled
        toggle?.isEnabled = enabled
        stepper?.isEnabled = enabled
        slider?.isEnabled = enabled
        resetButton.isEnabled = enabled
        valueEditor?.setEnabled(enabled)
        popup?.isEnabled = enabled
        segments?.isEnabled = enabled
        fontPicker?.setEnabled(enabled)
    }
}
