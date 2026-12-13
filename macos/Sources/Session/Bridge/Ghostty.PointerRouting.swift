import Foundation
import GhosttyKit

/// Keep UI, clipboard, file lookups and PTY writes out of the grid lock.
private struct PointerEffects {
    var report = ghostty_pointer_report_s()
    var paste: Ghostty.Surface.Command?
    var open: (text: String, osc8: Bool, directory: String?)?
    var shape: ghostty_action_mouse_shape_e?
    var preview: String?
    var refreshPreview = false
    var redraw = false
}

extension Ghostty.SurfaceCallbackContext {
    func showPointer() {
        guard pointer.hidden else { return }
        pointer.hidden = false
        view?.setCursorVisibility(true)
    }

    func hidePointer() {
        guard !pointer.hidden else { return }
        pointer.hidden = true
        view?.setCursorVisibility(false)
    }

    func routePointer(_ event: SessionPointer.Event, mods: UInt16) -> Bool {
        guard let channel = sessionGrid else { return false }
        if event != .keyboard { showPointer() }
        var effects = PointerEffects()
        let handled = channel.read(demand: true) {
            let target = pointerTarget(channel.grid)
            return handlePointer(event, target: target, mods: mods & 15, effects: &effects)
        }
        if effects.redraw { wakeRenderer() }
        if let shape = effects.shape, let style = CursorStyle(coreShape: shape) { view?.setCursorShape(style) }
        if effects.refreshPreview, view?.hoverUrl != effects.preview { view?.hoverUrl = effects.preview }
        if event != .keyboard {
            sendMouseReport(effects.report, mods: mods)
            flushPointerEffects()
            updateSelectionScroll()
        }
        if let paste = effects.paste { _ = surface?.perform(paste) }
        if let link = effects.open {
            var text = link.text
            if !link.osc8, !text.hasPrefix("/"), let directory = link.directory {
                let file = URL(filePath: directory, directoryHint: .isDirectory).appending(path: text).standardizedFileURL
                if FileManager.default.fileExists(atPath: file.path) { text = file.path }
            }
            _ = Ghostty.App.openLink(text, osc8: link.osc8)
        }
        return handled
    }

    private func capturesShift(_ grid: TerminalGrid) -> Bool {
        switch inputPolicy.capture {
        case .always: return true
        case .never: return false
        case .enabled, .disabled:
            switch (grid.state.pointee.flags & TerminalGridFlags.shiftCapture) >> 3 {
            case 1: return false
            case 2: return true
            default: return inputPolicy.capture == .enabled
            }
        }
    }

    private func handlePointer(_ event: SessionPointer.Event, target: PointerTarget,
                               mods: UInt16, effects: inout PointerEffects) -> Bool {
        let grid = target.host.grid
        let modes = grid.modes.pointee
        let tracking = modes.mouse_tracking != MouseTracking.disabled.rawValue
        let override = mods & 1 != 0 && !capturesShift(grid)
        let renderer = target.source.pointer!
        let effective = tracking && override ? mods & ~1 : mods
        if renderer.pointee.mods != effective {
            renderer.pointee.mods = effective
            grid.state.pointee.flags |= TerminalGridFlags.clear
            effects.redraw = true
        }
        pointer.mods = mods
        let buttons = status.pointee.pressed_buttons
        let leftDown = buttons & 2 != 0
        if event == .motion || event == .keyboard {
            updateHover(target, tracking: tracking, enabled: !tracking || override, leftDown: leftDown,
                        keyboard: event == .keyboard, effects: &effects)
            if event == .keyboard { return true }
        }
        if event == .button(1, pressed: false), releasePointer(target, effects: &effects) { return true }
        if tracking && inputPolicy.reporting && (!override || (event == .motion && buttons == 0)) {
            let action: UInt8, button: Int32
            if case .button(let raw, let pressed) = event {
                _ = applySelection(nil, in: grid)
                stopGesture(in: grid)
                status.pointee.selection_scroll_active = false
                action = pressed ? 0 : 1
                button = Int32(raw)
            } else {
                action = 2
                button = buttons == 0 ? -1 : Int32(buttons.trailingZeroBitCount)
            }
            if let y = target.reportY {
                effects.report = .init(y: y, button: button, action: action, tracking: modes.mouse_tracking, format: modes.mouse_format)
            }
            return true
        }
        switch event {
        case .motion:
            if leftDown { dragPointer(target) }
            return true
        case .button(1, pressed: true):
            let time = gesture.time
            if override, target.host.view.selection.start != nil, gesture.count > 0, time.present,
               clock_gettime_nsec_np(CLOCK_UPTIME_RAW) &- time.low > selectionPolicy.repeatInterval {
                dragPointer(target)
                return true
            }
            if var pin = target.pin, moveSelection(.press, in: target.host, position: &pin, output: mods & 8 != 0),
               gesture.count == 2, let link = pointer.link(target, policy: inputPolicy, matchText: true) {
                _ = applySelection(link.span, in: grid)
            }
        case .button(2, pressed: true): return rightClick(target, effects: &effects)
        case .button(3, pressed: true):
            switch inputPolicy.middle {
            case .clipboard: effects.paste = .paste
            case .primary: effects.paste = .pasteSelection
            case .ignore: break
            }
        default: break
        }
        return false
    }

    private func dragPointer(_ target: PointerTarget) {
        rectangleDrag = pointer.mods & 4 != 0
        guard var pin = target.pin, gesture.validAnchor(in: target.host.screens) != nil else { return }
        _ = moveSelection(.drag, in: target.host, position: &pin)
    }

    private func releasePointer(_ target: PointerTarget, effects: inout PointerEffects) -> Bool {
        let clicked: Bool
        if var pin = target.pin { clicked = moveSelection(.release, in: target.host, position: &pin) } else { clicked = moveSelection(.release, in: target.host, position: nil) }
        guard clicked else { return false }
        if pointer.overLink, let link = pointer.link(target, policy: inputPolicy) {
            let pwd = target.host.grid.buffers.pointee.directory
            let directory = pwd.length > 0 ? String(bytes: UnsafeBufferPointer(start: pwd.bytes, count: pwd.length), encoding: .utf8) : nil
            effects.open = (link.text, link.osc8, directory)
            return true
        }
        guard selectionPolicy.promptClick, let reply = target.host.promptClick() else { return false }
        promptReply = reply
        return true
    }

    private func rightClick(_ target: PointerTarget, effects: inout PointerEffects) -> Bool {
        let host = target.host
        guard let pin = target.pin else { return false }
        switch inputPolicy.right {
        case .ignore: break
        case .menu:
            if let bounds = SurfaceTextRead(view: host.view).bounds(.selection),
               ScreenSelection.contains(top: bounds.start, bottom: bounds.end, position: pin, rectangle: bounds.rectangle) { return false }
            if let span = pointer.link(target, policy: inputPolicy)?.span ?? host.query(.word, at: pin),
               applySelection(span, in: host.grid) { _ = capturePointerCopy(automatic: true) }
            return false
        case .copy, .copyOrPaste:
            if host.view.selection.start != nil {
                guard capturePointerCopy(automatic: false) else { return false }
                _ = applySelection(nil, in: host.grid)
            } else if inputPolicy.right == .copyOrPaste { effects.paste = .paste }
        case .paste:
            _ = applySelection(nil, in: host.grid)
            effects.paste = .paste
        }
        return true
    }

    private func updateHover(_ target: PointerTarget, tracking: Bool, enabled: Bool, leftDown: Bool,
                             keyboard: Bool, effects: inout PointerEffects) {
        let host = target.host
        let render = target.source.pointer!
        let old = render.pointee
        var eligible = enabled && status.pointee.pointer_x >= 0 && status.pointee.pointer_y >= 0 && old.mods == 8
        if eligible && leftDown, let anchor = gesture.validAnchor(in: host.screens)?.pointee, let hit = target.pin {
            eligible = anchor.node == hit.node && anchor.x == hit.x && anchor.y == hit.y
        }
        let link = eligible ? pointer.link(target, policy: inputPolicy) : nil
        render.pointee.present = link != nil
        render.pointee.x = host.view.mouse_x
        render.pointee.y = host.view.mouse_y
        if pointer.overLink || link != nil {
            effects.refreshPreview = true
            if let link, inputPolicy.preview == .all || (inputPolicy.preview == .osc8 && link.osc8) {
                effects.preview = link.text
            }
            if pointer.overLink != (link != nil) || old.x != host.view.mouse_x || old.y != host.view.mouse_y {
                host.grid.activeStorage.dirty.pointee |= 2
                effects.redraw = true
            }
        }
        let wasOver = pointer.overLink
        pointer.overLink = link != nil
        if pointer.overLink {
            if !wasOver { effects.shape = GHOSTTY_MOUSE_SHAPE_POINTER }
        } else if wasOver || (keyboard && !pointer.hidden) {
            let shift = pointer.mods & 1 != 0
            if pointer.mods & 4 != 0 && (!tracking || shift) { effects.shape = GHOSTTY_MOUSE_SHAPE_CROSSHAIR } else if shift { effects.shape = GHOSTTY_MOUSE_SHAPE_TEXT } else { effects.shape = .init(rawValue: UInt32(host.grid.state.pointee.mouse_shape)) }
        }
    }
}
