import AppKit

extension TerminalRuntime.SurfaceView {
    func contextMenu(for event: NSEvent) -> NSMenu? {
        // We only support right-click menus
        switch event.type {
        case .rightMouseDown:
            // Good
            break

        case .leftMouseDown:
            if !event.modifierFlags.contains(.control) {
                return nil
            }

            // In this case, AppKit calls menu BEFORE calling any mouse events.
            // If mouse capturing is enabled then we never show the context menu
            // so that we can handle ctrl+left-click in the terminal app.
            guard let surfaceModel else { return nil }
            if surfaceModel.mouseCaptured {
                return nil
            }

            // If we return a non-nil menu then mouse events will never be
            // processed by the core, so we need to manually send a right
            // mouse down event.
            //
            // Note this never sounds a right mouse up event but that's the
            // same as normal right-click with capturing disabled from AppKit.
            surfaceModel.sendMouseButton(event.terminalButton(.press, .right))

        default:
            return nil
        }

        let menu = NSMenu()

        // We just use a floating var so we can easily setup metadata on each item
        // in a row without storing it all.
        var item: NSMenuItem

        // If we have a selection, add copy
        if let text = self.accessibilitySelectedText(), text.count > 0 {
            menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
        }
        menu.addItem(withTitle: "Paste", action: #selector(paste(_:)), keyEquivalent: "")

        menu.addItem(.separator())
        item = menu.addItem(withTitle: "Split Right", action: #selector(splitRight(_:)), keyEquivalent: "")
        item.setImageIfDesired(systemSymbolName: "rectangle.righthalf.inset.filled")
        item = menu.addItem(withTitle: "Split Left", action: #selector(splitLeft(_:)), keyEquivalent: "")
        item.setImageIfDesired(systemSymbolName: "rectangle.leadinghalf.inset.filled")
        item = menu.addItem(withTitle: "Split Down", action: #selector(splitDown(_:)), keyEquivalent: "")
        item.setImageIfDesired(systemSymbolName: "rectangle.bottomhalf.inset.filled")
        item = menu.addItem(withTitle: "Split Up", action: #selector(splitUp(_:)), keyEquivalent: "")
        item.setImageIfDesired(systemSymbolName: "rectangle.tophalf.inset.filled")

        menu.addItem(.separator())
        item = menu.addItem(withTitle: "Reset Terminal", action: #selector(resetTerminal(_:)), keyEquivalent: "")
        item.setImageIfDesired(systemSymbolName: "arrow.trianglehead.2.clockwise")
        item = menu.addItem(withTitle: "Terminal Read-only", action: #selector(toggleReadonly(_:)), keyEquivalent: "")
        item.setImageIfDesired(systemSymbolName: "eye.fill")
        item.state = readonly ? .on : .off
        menu.addItem(.separator())
        item = menu.addItem(withTitle: "Change Tab Title...", action: #selector(BaseTerminalController.changeTabTitle(_:)), keyEquivalent: "")
        item.setImageIfDesired(systemSymbolName: "pencil.line")
        menu.addItem(withTitle: "Change Terminal Title...", action: #selector(changeTitle(_:)), keyEquivalent: "")

        return menu
    }

    // MARK: Menu Handlers

    func performMenuCommand(_ command: TerminalRuntime.Surface.Command) {
        guard let surface = surfaceModel else { return }
        if !surface.perform(command) {
            AppDelegate.logger.warning("action failed action=\(String(describing: command), privacy: .public)")
        }
    }

    @IBAction func copy(_ sender: Any?) {
        performMenuCommand(.copy)
    }

    @IBAction func paste(_ sender: Any?) {
        performMenuCommand(.paste)
    }

    @IBAction func pasteAsPlainText(_ sender: Any?) {
        performMenuCommand(.paste)
    }

    @IBAction func pasteSelection(_ sender: Any?) {
        performMenuCommand(.pasteSelection)
    }

    @IBAction func find(_ sender: Any?) {
        performMenuCommand(.startSearch)
    }

    @IBAction func selectionForFind(_ sender: Any?) {
        performMenuCommand(.searchSelection)
    }

    @IBAction func scrollToSelection(_ sender: Any?) {
        performMenuCommand(.scrollToSelection)
    }

    @IBAction func findNext(_ sender: Any?) {
        _ = self.navigateSearchToNext()
    }

    @IBAction func findPrevious(_ sender: Any?) {
        _ = navigateSearchToPrevious()
    }

    @IBAction func findHide(_ sender: Any?) {
        surfaceModel?.endSearch()
    }

    @IBAction func toggleReadonly(_ sender: Any?) {
        performMenuCommand(.toggleReadonly)
    }

    func split(_ direction: SplitTree<TerminalRuntime.SurfaceView>.NewDirection) {
        guard let owner = windowRegistry.owner(of: self), let config = surfaceModel?.splitConfiguration else { return }
        owner.newSplit(at: self, direction: direction, baseConfig: config)
    }

    @IBAction func splitRight(_ sender: Any) {
        split(.right)
    }

    @IBAction func splitLeft(_ sender: Any) {
        split(.left)
    }

    @IBAction func splitDown(_ sender: Any) {
        split(.down)
    }

    @IBAction func splitUp(_ sender: Any) {
        split(.up)
    }

    @objc func resetTerminal(_ sender: Any) {
        performMenuCommand(.reset)
    }

    @IBAction func changeTitle(_ sender: Any) {
        promptTitle()
    }
}

extension TerminalRuntime.SurfaceView: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(pasteSelection):
            let pb = NSPasteboard.misttySelection
            guard let str = pb.getOpinionatedStringContents() else { return false }
            return !str.isEmpty

        case #selector(findHide):
            return searchState != nil

        case #selector(toggleReadonly):
            item.state = readonly ? .on : .off
            return true

        case #selector(copy(_:)):
            // We only enable copy menu item when there're actual selected text
            if let text = self.accessibilitySelectedText(), text.count > 0 {
                return true
            } else {
                return false
            }

        default:
            return true
        }
    }
}
