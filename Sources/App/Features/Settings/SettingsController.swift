import AppKit

private final class SettingsWindow: NSWindow {
    var focusSearchAction: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command {
            let key = event.charactersIgnoringModifiers?.lowercased()
            if key == "f" {
                focusSearchAction?()
                return true
            }
            if let editor = firstResponder as? NSTextView {
                switch key {
                case "a": editor.selectAll(nil); return true
                case "c": editor.copy(nil); return true
                case "v": editor.pasteAsPlainText(nil); return true
                case "x": editor.cut(nil); return true
                default: break
                }
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

private final class SettingsList: NSStackView {
    override var isFlipped: Bool { true }
}

private final class SettingsSidebarPill: NSView {
    private(set) var isSelected = false
    let iconView = NSImageView()
    let button: SettingsButton

    init(title: String, symbol: String, action: @escaping () -> Void) {
        button = SettingsButton(title, handler: action)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous

        iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
            .withSymbolConfiguration(.init(pointSize: 13.5, weight: .medium))
        iconView.imageScaling = .scaleProportionallyDown
        iconView.translatesAutoresizingMaskIntoConstraints = false

        button.isBordered = false
        button.alignment = .left
        button.font = SettingsTypography.sidebarItem
        button.wantsLayer = true
        button.layer?.backgroundColor = NSColor.clear.cgColor
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)

        addSubview(iconView)
        addSubview(button)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 32),
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 18),
            iconView.heightAnchor.constraint(equalToConstant: 18),
            button.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            button.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            button.topAnchor.constraint(equalTo: topAnchor),
            button.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        setSelected(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func setSelected(_ selected: Bool) {
        isSelected = selected
        button.setAccessibilityValue(selected ? "Selected" : "")
        updateAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            button.layer?.backgroundColor = NSColor.clear.cgColor
            if isSelected {
                layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
                iconView.contentTintColor = .controlAccentColor
                button.contentTintColor = .controlAccentColor
            } else {
                layer?.backgroundColor = NSColor.clear.cgColor
                iconView.contentTintColor = .secondaryLabelColor
                button.contentTintColor = .labelColor
            }
        }
    }
}

private final class SettingsSearchChrome: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 8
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
            layer?.backgroundColor = (isDark ? NSColor.white.withAlphaComponent(0.08) : NSColor.black.withAlphaComponent(0.05)).cgColor
            layer?.borderColor = (isDark ? NSColor.white.withAlphaComponent(0.12) : NSColor.black.withAlphaComponent(0.10)).cgColor
        }
    }
}

@MainActor final class SettingsController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    let model: SettingsModel
    private struct CategorySpec {
        let name: String
        let symbol: String
        let subtitle: String
    }
    private let categories: [CategorySpec] = [
        .init(name: "General", symbol: "gearshape", subtitle: "Startup behavior, shell, and window defaults"),
        .init(name: "Appearance", symbol: "paintbrush", subtitle: "Fonts, color themes, surface opacity, and cursor motion"),
        .init(name: "Windows", symbol: "macwindow", subtitle: "Dimensions, titlebar chrome, splits, and tabs"),
        .init(name: "Quick Terminal", symbol: "bolt", subtitle: "Drop-down position, animation, and space behavior"),
        .init(name: "Input", symbol: "keyboard", subtitle: "Keybindings, Option key, and smooth scrolling"),
        .init(name: "Terminal", symbol: "terminal", subtitle: "Scrollback, shell integration, and clipboard"),
        .init(name: "Security", symbol: "lock.shield", subtitle: "AppleScript, Shortcuts, and clipboard permissions"),
        .init(name: "Advanced", symbol: "slider.horizontal.3", subtitle: "Environment variables, diagnostics, and overrides")
    ]
    private let preferences: UserDefaults
    private var category: Int
    private var query = ""
    private let rows = SettingsList()
    private let search = NSTextField()
    private var searchClearButton: SettingsButton!
    private let pageTitle = settingsLabel("", font: SettingsTypography.pageTitle)
    private let pageSubtitle = settingsLabel("", muted: true, font: SettingsTypography.pageSubtitle)
    private let dirtyPill = NSView()
    private let dirtyPillLabel = settingsLabel("", font: NSFont.systemFont(ofSize: 11.5, weight: .medium))
    private let livePreview = SettingsLivePreview()
    private let fontStyleNoticeBanner = NSView()
    private let fontStyleNoticeLabel = settingsLabel("", font: SettingsTypography.caption)
    private let nonMonospaceNoticeBanner = NSView()
    private let nonMonospaceNoticeLabel = settingsLabel("", font: SettingsTypography.caption)
    private let status = settingsLabel("", muted: true, font: SettingsTypography.caption)
    private let diagnostics = settingsLabel("", font: SettingsTypography.caption)
    private var rowViews: [String: SettingsRow] = [:]
    private var cachedRows: [String: SettingsRow] = [:]
    private var decorations: [String: NSView] = [:]
    private var listStates: [String: SettingsListEditor.State] = [:]
    private var renderedKeys: [String] = []
    private var renderedSearch = false
    private var categoryPills: [SettingsSidebarPill] = []
    private var saveButton: SettingsButton!
    private var discardButton: SettingsButton!
    private var resetButton: SettingsButton!
    private let fieldEditor = SettingsTextView()
    private var collapsedSections: Set<String> = ["Advanced Typography"]
    private var renderedContext: [String: String] = [:]
    private var renderedErrors: [String: String] = [:]
    private var renderedEnabled: Bool?
    private var renderedPreset: Bool?
    private var closeValidationTask: Task<Void, Never>?
    private var loadTask: Task<Void, Never>?
    private var categoryOffsets: [Int: NSPoint] = [:]

    init(store: SettingsStore, preferences: UserDefaults = .mistty) {
        model = SettingsModel(store: store, loadImmediately: false)
        self.preferences = preferences
        category = min(8, max(1, preferences.integer(forKey: "settings.category")))
        super.init(window: nil)
        let window = SettingsWindow(contentRect: NSRect(x: 0, y: 0, width: 1020, height: 740),
                                    styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                    backing: .buffered, defer: false)
        window.title = "Mistty · Settings"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.backgroundColor = .windowBackgroundColor
        window.minSize = NSSize(width: 840, height: 600)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.delegate = self
        window.setFrameAutosaveName("mistty-settings")
        if !window.setFrameUsingName("mistty-settings") { window.center() }
        window.focusSearchAction = { [weak self] in self?.focusSearch() }
        self.window = window
        fieldEditor.isFieldEditor = true
        fieldEditor.configurePlainText()
        fieldEditor.font = SettingsTypography.control
        model.stateChanged = { [weak self] in self?.updateState() }
        buildContent()
        renderRows()
        updateState()
        loadSettings()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func present() {
        if window?.isVisible != true && !model.dirty { loadSettings() }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func focusSearch() {
        window?.makeFirstResponder(search)
        search.currentEditor()?.selectAll(nil)
    }

    func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? { fieldEditor }

    @IBAction func close(_ sender: Any?) { window?.performClose(sender) }
    @IBAction func closeWindow(_ sender: Any?) { window?.performClose(sender) }
    @objc func cancel(_ sender: Any?) { window?.performClose(sender) }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        confirmClose { sender.close() }
    }

    func confirmClose(
        runModal: @escaping (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() },
        afterSave: @escaping () -> Void
    ) -> Bool {
        guard !model.isBusy, closeValidationTask == nil else { return false }
        guard model.dirty else { return true }
        if model.validationPending {
            closeValidationTask = Task { [weak self] in
                guard let self else { return }
                defer { closeValidationTask = nil }
                guard await model.flushValidationAsync() else { return }
                if !model.dirty { afterSave() } else { presentCloseConfirmation(runModal: runModal, afterSave: afterSave) }
            }
            return false
        }
        presentCloseConfirmation(runModal: runModal, afterSave: afterSave)
        return false
    }

    private func presentCloseConfirmation(runModal: (NSAlert) -> NSApplication.ModalResponse, afterSave: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = "Save changes?"
        alert.informativeText = model.canSave ? "Restart the app to apply saved changes." : "Fix the invalid settings or discard your changes."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Discard Changes")
        alert.addButton(withTitle: "Keep Editing")
        alert.buttons[0].isEnabled = model.canSave
        switch runModal(alert) {
        case .alertFirstButtonReturn:
            Task { if await model.saveAsync() { afterSave() } }
        case .alertSecondButtonReturn:
            Task {
                guard await model.discardDraft() else { return }
                refreshLoadedRows()
                afterSave()
            }
        default: break
        }
    }

    private func buildContent() {
        guard let root = window?.contentView else { return }

        // Left translucent macOS sidebar
        let sidebar = NSVisualEffectView()
        sidebar.material = .sidebar
        sidebar.blendingMode = .behindWindow
        sidebar.state = .followsWindowActiveState
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(sidebar)

        let sidebarStack = NSStackView()
        sidebarStack.orientation = .vertical
        sidebarStack.alignment = .leading
        sidebarStack.spacing = 4
        sidebarStack.edgeInsets = NSEdgeInsets(top: 44, left: 12, bottom: 14, right: 12)
        sidebarStack.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(sidebarStack)
        NSLayoutConstraint.activate([
            sidebarStack.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            sidebarStack.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            sidebarStack.topAnchor.constraint(equalTo: sidebar.topAnchor),
            sidebarStack.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor)
        ])

        // Rounded macOS search bar inside sidebar
        let searchChrome = SettingsSearchChrome()
        searchChrome.translatesAutoresizingMaskIntoConstraints = false
        let searchIcon = NSImageView()
        searchIcon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "Search")?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        searchIcon.contentTintColor = .secondaryLabelColor
        searchIcon.translatesAutoresizingMaskIntoConstraints = false
        search.cell = SettingsTextCell(textCell: "")
        search.font = SettingsTypography.control
        search.textColor = .labelColor
        search.isEditable = true
        search.isSelectable = true
        search.focusRingType = .none
        search.isBezeled = false
        search.drawsBackground = false
        search.placeholderString = "Search settings"
        search.delegate = self
        search.setAccessibilityIdentifier("settings.search")
        search.translatesAutoresizingMaskIntoConstraints = false
        searchClearButton = SettingsButton("") { [weak self] in self?.clearSearch() }
        searchClearButton.isBordered = false
        searchClearButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Clear search")?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
        searchClearButton.contentTintColor = .tertiaryLabelColor
        searchClearButton.isHidden = true
        searchClearButton.translatesAutoresizingMaskIntoConstraints = false
        searchChrome.addSubview(searchIcon)
        searchChrome.addSubview(search)
        searchChrome.addSubview(searchClearButton)
        NSLayoutConstraint.activate([
            searchChrome.heightAnchor.constraint(equalToConstant: 28),
            searchIcon.leadingAnchor.constraint(equalTo: searchChrome.leadingAnchor, constant: 8),
            searchIcon.centerYAnchor.constraint(equalTo: searchChrome.centerYAnchor),
            searchIcon.widthAnchor.constraint(equalToConstant: 14),
            searchIcon.heightAnchor.constraint(equalToConstant: 14),
            search.leadingAnchor.constraint(equalTo: searchIcon.trailingAnchor, constant: 6),
            search.trailingAnchor.constraint(equalTo: searchClearButton.leadingAnchor, constant: -4),
            search.centerYAnchor.constraint(equalTo: searchChrome.centerYAnchor),
            searchClearButton.trailingAnchor.constraint(equalTo: searchChrome.trailingAnchor, constant: -6),
            searchClearButton.centerYAnchor.constraint(equalTo: searchChrome.centerYAnchor),
            searchClearButton.widthAnchor.constraint(equalToConstant: 16),
            searchClearButton.heightAnchor.constraint(equalToConstant: 16)
        ])
        sidebarStack.addArrangedSubview(searchChrome)
        searchChrome.widthAnchor.constraint(equalTo: sidebarStack.widthAnchor, constant: -24).isActive = true

        let searchSpacer = NSView()
        searchSpacer.heightAnchor.constraint(equalToConstant: 6).isActive = true
        sidebarStack.addArrangedSubview(searchSpacer)

        for (index, spec) in categories.enumerated() {
            let pill = SettingsSidebarPill(title: spec.name, symbol: spec.symbol) { [weak self] in
                self?.selectCategory(index + 1)
            }
            sidebarStack.addArrangedSubview(pill)
            pill.widthAnchor.constraint(equalTo: sidebarStack.widthAnchor, constant: -24).isActive = true
            categoryPills.append(pill)
        }

        let sidebarFlex = NSView()
        sidebarFlex.setContentHuggingPriority(.init(1), for: .vertical)
        sidebarStack.addArrangedSubview(sidebarFlex)

        let versionText = Bundle.main.infoDictionary?["MisttyVersion"] as? String
            ?? Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
            ?? ""
        let versionLabel = settingsLabel(versionText.isEmpty ? "Mistty" : "Mistty \(versionText)", muted: true, font: NSFont.systemFont(ofSize: 11, weight: .regular))
        versionLabel.textColor = .tertiaryLabelColor
        sidebarStack.addArrangedSubview(versionLabel)

        // Vertical separator between sidebar and detail pane
        let splitDivider = NSBox()
        splitDivider.boxType = .separator
        splitDivider.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(splitDivider)

        // Right content pane
        let detail = NSView()
        detail.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(detail)

        NSLayoutConstraint.activate([
            sidebar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sidebar.topAnchor.constraint(equalTo: root.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: 216),
            splitDivider.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            splitDivider.topAnchor.constraint(equalTo: root.topAnchor),
            splitDivider.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            splitDivider.widthAnchor.constraint(equalToConstant: 1),
            detail.leadingAnchor.constraint(equalTo: splitDivider.trailingAnchor),
            detail.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            detail.topAnchor.constraint(equalTo: root.topAnchor),
            detail.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])

        // Top page header bar
        let header = NSStackView()
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 12
        header.edgeInsets = NSEdgeInsets(top: 22, left: 24, bottom: 14, right: 24)
        header.translatesAutoresizingMaskIntoConstraints = false

        let headerText = NSStackView()
        headerText.orientation = .vertical
        headerText.alignment = .leading
        headerText.spacing = 2
        headerText.addArrangedSubview(pageTitle)
        headerText.addArrangedSubview(pageSubtitle)
        header.addArrangedSubview(headerText)

        let headerSpacer = NSView()
        headerSpacer.setContentHuggingPriority(.init(1), for: .horizontal)
        header.addArrangedSubview(headerSpacer)

        dirtyPill.wantsLayer = true
        dirtyPill.layer?.cornerRadius = 11
        dirtyPill.layer?.cornerCurve = .continuous
        dirtyPill.layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.16).cgColor
        dirtyPill.isHidden = true
        dirtyPill.translatesAutoresizingMaskIntoConstraints = false
        dirtyPillLabel.textColor = .systemOrange
        dirtyPillLabel.translatesAutoresizingMaskIntoConstraints = false
        dirtyPill.addSubview(dirtyPillLabel)
        NSLayoutConstraint.activate([
            dirtyPillLabel.leadingAnchor.constraint(equalTo: dirtyPill.leadingAnchor, constant: 10),
            dirtyPillLabel.trailingAnchor.constraint(equalTo: dirtyPill.trailingAnchor, constant: -10),
            dirtyPillLabel.topAnchor.constraint(equalTo: dirtyPill.topAnchor, constant: 4),
            dirtyPillLabel.bottomAnchor.constraint(equalTo: dirtyPill.bottomAnchor, constant: -4)
        ])
        header.addArrangedSubview(dirtyPill)

        let headerRule = NSBox()
        headerRule.boxType = .separator
        headerRule.translatesAutoresizingMaskIntoConstraints = false

        // Scrollable grouped cards area
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 14
        rows.edgeInsets = NSEdgeInsets(top: 16, left: 24, bottom: 20, right: 24)
        rows.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = rows
        rows.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true

        // Notice banner when font-style auto-resets
        fontStyleNoticeBanner.wantsLayer = true
        fontStyleNoticeBanner.layer?.cornerRadius = 8
        fontStyleNoticeBanner.layer?.cornerCurve = .continuous
        fontStyleNoticeBanner.layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.14).cgColor
        fontStyleNoticeBanner.isHidden = true
        fontStyleNoticeLabel.textColor = .systemOrange
        fontStyleNoticeLabel.translatesAutoresizingMaskIntoConstraints = false
        fontStyleNoticeBanner.addSubview(fontStyleNoticeLabel)
        NSLayoutConstraint.activate([
            fontStyleNoticeLabel.leadingAnchor.constraint(equalTo: fontStyleNoticeBanner.leadingAnchor, constant: 12),
            fontStyleNoticeLabel.trailingAnchor.constraint(equalTo: fontStyleNoticeBanner.trailingAnchor, constant: -12),
            fontStyleNoticeLabel.topAnchor.constraint(equalTo: fontStyleNoticeBanner.topAnchor, constant: 7),
            fontStyleNoticeLabel.bottomAnchor.constraint(equalTo: fontStyleNoticeBanner.bottomAnchor, constant: -7)
        ])

        // Advisory banner when primary font-family is proportional (non-monospace)
        nonMonospaceNoticeBanner.wantsLayer = true
        nonMonospaceNoticeBanner.layer?.cornerRadius = 8
        nonMonospaceNoticeBanner.layer?.cornerCurve = .continuous
        nonMonospaceNoticeBanner.layer?.backgroundColor = NSColor.systemBlue.withAlphaComponent(0.12).cgColor
        nonMonospaceNoticeBanner.isHidden = true
        nonMonospaceNoticeBanner.setAccessibilityIdentifier("settings.font.non-monospace-notice")
        nonMonospaceNoticeLabel.textColor = .labelColor
        nonMonospaceNoticeLabel.translatesAutoresizingMaskIntoConstraints = false
        nonMonospaceNoticeBanner.addSubview(nonMonospaceNoticeLabel)
        NSLayoutConstraint.activate([
            nonMonospaceNoticeLabel.leadingAnchor.constraint(equalTo: nonMonospaceNoticeBanner.leadingAnchor, constant: 12),
            nonMonospaceNoticeLabel.trailingAnchor.constraint(equalTo: nonMonospaceNoticeBanner.trailingAnchor, constant: -12),
            nonMonospaceNoticeLabel.topAnchor.constraint(equalTo: nonMonospaceNoticeBanner.topAnchor, constant: 7),
            nonMonospaceNoticeLabel.bottomAnchor.constraint(equalTo: nonMonospaceNoticeBanner.bottomAnchor, constant: -7)
        ])

        // Diagnostics line above footer
        diagnostics.textColor = .systemRed
        diagnostics.maximumNumberOfLines = 4
        diagnostics.setAccessibilityIdentifier("settings.errors")
        diagnostics.translatesAutoresizingMaskIntoConstraints = false

        let footerRule = NSBox()
        footerRule.boxType = .separator
        footerRule.translatesAutoresizingMaskIntoConstraints = false

        // Single-row footer bar
        status.maximumNumberOfLines = 1
        status.lineBreakMode = .byTruncatingTail
        status.alignment = .right
        status.setContentHuggingPriority(.init(1), for: .horizontal)
        status.setAccessibilityIdentifier("settings.status")

        let footer = NSStackView()
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 8
        footer.edgeInsets = NSEdgeInsets(top: 10, left: 24, bottom: 12, right: 24)
        footer.translatesAutoresizingMaskIntoConstraints = false
        resetButton = SettingsButton("Restore Defaults") { [weak self] in self?.resetDefaults() }
        footer.addArrangedSubview(resetButton)
        discardButton = SettingsButton("Discard Changes") { [weak self] in self?.reload() }
        footer.addArrangedSubview(discardButton)
        footer.addArrangedSubview(status)
        saveButton = SettingsButton("Save") { [weak self] in self?.save() }
        saveButton.keyEquivalent = "s"
        saveButton.keyEquivalentModifierMask = .command
        saveButton.bezelColor = .controlAccentColor
        saveButton.setAccessibilityIdentifier("settings.save")
        footer.addArrangedSubview(saveButton)

        let detailStack = NSStackView()
        detailStack.orientation = .vertical
        detailStack.alignment = .leading
        detailStack.spacing = 0
        detailStack.translatesAutoresizingMaskIntoConstraints = false
        detail.addSubview(detailStack)
        NSLayoutConstraint.activate([
            detailStack.leadingAnchor.constraint(equalTo: detail.leadingAnchor),
            detailStack.trailingAnchor.constraint(equalTo: detail.trailingAnchor),
            detailStack.topAnchor.constraint(equalTo: detail.topAnchor),
            detailStack.bottomAnchor.constraint(equalTo: detail.bottomAnchor)
        ])

        let diagWrapper = NSStackView()
        diagWrapper.orientation = .vertical
        diagWrapper.alignment = .leading
        diagWrapper.edgeInsets = NSEdgeInsets(top: 6, left: 24, bottom: 6, right: 24)
        diagWrapper.addArrangedSubview(diagnostics)
        diagnostics.widthAnchor.constraint(equalTo: diagWrapper.widthAnchor, constant: -48).isActive = true

        detailStack.addArrangedSubview(header)
        detailStack.addArrangedSubview(headerRule)
        detailStack.addArrangedSubview(scroll)
        detailStack.addArrangedSubview(diagWrapper)
        detailStack.addArrangedSubview(footerRule)
        detailStack.addArrangedSubview(footer)

        for view in [header, headerRule, scroll, diagWrapper, footerRule, footer] {
            view.widthAnchor.constraint(equalTo: detailStack.widthAnchor).isActive = true
        }
    }

    private func selectCategory(_ category: Int) {
        if query.isEmpty { categoryOffsets[self.category] = rows.enclosingScrollView?.contentView.bounds.origin }
        self.category = category
        preferences.set(category, forKey: "settings.category")
        query = ""
        search.stringValue = ""
        searchClearButton.isHidden = true
        renderRows(offset: categoryOffsets[category] ?? .zero)
    }

    private func clearSearch() {
        query = ""
        search.stringValue = ""
        searchClearButton.isHidden = true
        renderRows(offset: categoryOffsets[category] ?? .zero)
    }

    func controlTextDidChange(_ obj: Notification) {
        query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        searchClearButton.isHidden = query.isEmpty
        renderRows(offset: .zero, searchOnly: true)
    }

    private func renderRows(offset: NSPoint? = nil, searchOnly: Bool = false) {
        let fields = SettingsField.visibleFields(category: category, query: query)
        let keys = fields.map(\.key)
        if searchOnly && renderedSearch && !query.isEmpty && keys == renderedKeys { return }
        renderedKeys = keys
        renderedSearch = !query.isEmpty
        let savedOffset = offset ?? rows.enclosingScrollView?.contentView.bounds.origin ?? .zero
        var desired: [NSView] = []
        rowViews = [:]
        renderedContext = [:]
        renderedErrors = [:]
        renderedEnabled = nil
        renderedPreset = nil

        for (index, pill) in categoryPills.enumerated() {
            pill.setSelected(query.isEmpty && index + 1 == category)
        }

        let spec = categories[category - 1]
        if query.isEmpty {
            pageTitle.stringValue = spec.name
            pageSubtitle.stringValue = spec.subtitle
        } else {
            pageTitle.stringValue = "\(fields.count) Search \(fields.count == 1 ? "Result" : "Results")"
            pageSubtitle.stringValue = "Matching \"\(query)\" across all categories"
        }

        if fields.isEmpty {
            desired.append(label("No matching settings", key: "empty", muted: true))
        } else if query.isEmpty && category == 2 {
            desired.append(livePreview)
            let sections = ["Font", "Colors", "Cursor", "Advanced Typography"]
            for section in sections {
                let sectionFields = fields.filter { $0.section == section }
                guard !sectionFields.isEmpty else { continue }
                if section == "Advanced Typography" {
                    let button = (decorations["section." + section] as? SettingsButton) ?? SettingsButton(section) { [weak self] in
                        guard let self else { return }
                        if self.collapsedSections.contains(section) { self.collapsedSections.remove(section) } else { self.collapsedSections.insert(section) }
                        self.renderRows()
                    }
                    decorations["section." + section] = button
                    button.title = "\(collapsedSections.contains(section) ? "▸" : "▾")  \(section) (\(sectionFields.count))"
                    button.font = SettingsTypography.sectionTitle
                    button.isBordered = false
                    button.contentTintColor = .secondaryLabelColor
                    button.setAccessibilityIdentifier("settings.section.\(section)")
                    desired.append(button)
                    if collapsedSections.contains(section) { continue }
                } else {
                    desired.append(sectionHeading(section, key: "section-heading." + section))
                    if section == "Font" {
                        desired.append(fontStyleNoticeBanner)
                        desired.append(nonMonospaceNoticeBanner)
                    }
                }
                desired.append(makeCard(for: sectionFields))
            }
        } else if !query.isEmpty {
            var groupsOrder: [String] = []
            var grouped: [String: [SettingsField]] = [:]
            for field in fields {
                let breadcrumb = categories[field.group - 1].name + (field.section.isEmpty ? "" : " · " + field.section)
                if grouped[breadcrumb] == nil { groupsOrder.append(breadcrumb) }
                grouped[breadcrumb, default: []].append(field)
            }
            for breadcrumb in groupsOrder {
                desired.append(sectionHeading(breadcrumb, key: "breadcrumb." + breadcrumb))
                desired.append(makeCard(for: grouped[breadcrumb] ?? []))
            }
        } else {
            desired.append(makeCard(for: fields))
        }

        reconcileTopLevel(desired)
        rows.layoutSubtreeIfNeeded()
        if let scroll = rows.enclosingScrollView {
            let maxY = max(0, rows.bounds.height - scroll.contentView.bounds.height)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: min(savedOffset.y, maxY)))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        updateState()
    }

    private func makeRow(for field: SettingsField) -> SettingsRow {
        let listState = listStates[field.key] ?? SettingsListEditor.State()
        listStates[field.key] = listState
        let row = cachedRows[field.key] ?? SettingsRow(
            field: field,
            value: model.displayed[field.key] ?? field.defaultValue,
            usesFontPreset: model.usesBundledFontPreset,
            context: model.displayed,
            listState: listState,
            presetSelected: { [weak self] families in
                self?.model.applyBundledFontPreset(families: families, deferred: true)
                self?.updateState()
            },
            resetRequested: { [weak self] in
                self?.model.resetField(field, deferred: true)
                self?.updateState()
            },
            changed: { [weak self] value in
                self?.model.edit(field, value: value, deferred: true)
                self?.updateState()
            }
        )
        cachedRows[field.key] = row
        rowViews[field.key] = row
        return row
    }

    private func makeCard(for fields: [SettingsField]) -> SettingsCardView {
        let card = SettingsCardView()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            stack.topAnchor.constraint(equalTo: card.topAnchor),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor)
        ])
        for (index, field) in fields.enumerated() {
            if index > 0 {
                let divider = NSBox()
                divider.boxType = .separator
                divider.setAccessibilityElement(false)
                let holder = NSView()
                divider.translatesAutoresizingMaskIntoConstraints = false
                holder.addSubview(divider)
                NSLayoutConstraint.activate([
                    divider.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 16),
                    divider.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -16),
                    divider.topAnchor.constraint(equalTo: holder.topAnchor),
                    divider.bottomAnchor.constraint(equalTo: holder.bottomAnchor)
                ])
                stack.addArrangedSubview(holder)
                holder.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
            let row = makeRow(for: field)
            if let oldStack = row.superview as? NSStackView {
                oldStack.removeArrangedSubview(row)
            }
            row.removeFromSuperview()
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return card
    }

    private func sectionHeading(_ title: String, key: String) -> NSTextField {
        let heading = (decorations[key] as? NSTextField) ?? settingsLabel(title, muted: true, font: SettingsTypography.sectionTitle)
        heading.stringValue = title.uppercased()
        decorations[key] = heading
        return heading
    }

    private func label(_ title: String, key: String, muted: Bool = false) -> NSTextField {
        let label = (decorations[key] as? NSTextField) ?? settingsLabel(title, muted: muted)
        label.stringValue = title
        decorations[key] = label
        return label
    }

    private func reconcileTopLevel(_ desired: [NSView]) {
        for view in rows.arrangedSubviews {
            rows.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for view in desired {
            rows.addArrangedSubview(view)
            if view is SettingsCardView || view === livePreview || view === fontStyleNoticeBanner || view === nonMonospaceNoticeBanner {
                view.widthAnchor.constraint(equalTo: rows.widthAnchor, constant: -48).isActive = true
            }
        }
    }

    private func updateState() {
        status.stringValue = model.status
        status.toolTip = model.status
        diagnostics.stringValue = model.errors.joined(separator: "\n")
        diagnostics.toolTip = model.diagnostics.map(\.rawMessage).joined(separator: "\n")
        diagnostics.isHidden = model.errors.isEmpty
        diagnostics.superview?.isHidden = model.errors.isEmpty
        saveButton.isEnabled = model.canSave
        discardButton.isEnabled = !model.isBusy && (model.dirty || model.record == nil)
        resetButton.isEnabled = !model.isBusy
        discardButton.title = model.record == nil ? "Retry" : "Discard Changes"
        window?.isDocumentEdited = model.dirty

        if model.dirty {
            let count = model.changedCount
            dirtyPillLabel.stringValue = "\(count) unsaved"
            dirtyPill.isHidden = false
        } else {
            dirtyPill.isHidden = true
        }

        if let notice = model.fontStyleResetNotice, !notice.isEmpty {
            fontStyleNoticeLabel.stringValue = notice
            fontStyleNoticeBanner.isHidden = false
        } else {
            fontStyleNoticeBanner.isHidden = true
        }

        let context = model.displayed
        let primaryFamily = (context["font-family"] ?? "")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? SettingsFontPicker.bundledFamily
        if !SettingsLivePreview.isMonospaceFamily(primaryFamily) {
            nonMonospaceNoticeLabel.stringValue = "\"\(primaryFamily)\" is a proportional (non-monospace) font, so terminal columns will look wide. For clean alignment, choose a monospace primary font and add \"\(primaryFamily)\" via Add Fallback."
            nonMonospaceNoticeBanner.isHidden = false
        } else {
            nonMonospaceNoticeBanner.isHidden = true
        }
        let enabled = model.record != nil && !model.isBusy
        let preset = model.usesBundledFontPreset
        let changed = Set(context.keys).union(renderedContext.keys).filter { context[$0] != renderedContext[$0] }
        let fontChanged = changed.contains { $0.hasPrefix("font-family") }
        for (key, row) in rowViews {
            let error = model.error(for: key)
            if renderedEnabled != enabled || renderedErrors[key] != error {
                row.showError(error, enabled: enabled)
            }
            if changed.contains(key) || renderedPreset != preset || (fontChanged && key.hasPrefix("font-style")) {
                row.refresh(context: context, preset: preset)
            }
            if let field = SettingsField.byKey[key] {
                row.updateBadges(unsaved: model.isUnsaved(key), customized: model.isCustomized(field), enabled: enabled)
            }
            renderedErrors[key] = error
        }
        if category == 2 && query.isEmpty {
            livePreview.update(context: context)
        }
        renderedContext = context
        renderedEnabled = enabled
        renderedPreset = preset
    }

    private func save() { Task { _ = await model.saveAsync() } }

    private func loadSettings(reset: Bool = false) {
        guard loadTask == nil, !model.isBusy else { return }
        loadTask = Task { [weak self] in
            guard let self else { return }
            defer { self.loadTask = nil }
            guard await self.model.reloadAsync(reset: reset) else { return }
            self.refreshLoadedRows()
        }
    }

    private func refreshLoadedRows() {
        listStates = [:]
        cachedRows = [:]
        renderRows()
    }

    private func reload() {
        if model.dirty {
            let alert = NSAlert()
            alert.messageText = "Discard unsaved changes?"
            alert.addButton(withTitle: "Discard and Reload")
            alert.addButton(withTitle: "Keep Editing")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        loadSettings()
    }

    private func resetDefaults() {
        let alert = NSAlert()
        alert.messageText = "Restore all defaults?"
        alert.informativeText = "Saved settings will be backed up. Unsaved changes will be discarded. Restart to apply."
        alert.addButton(withTitle: "Restore Defaults")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        loadSettings(reset: true)
    }
}
