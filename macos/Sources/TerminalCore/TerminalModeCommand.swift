// DECSET, DECRST, XTSAVE and XTRESTORE operate on the same screen state.
// A surface can additionally capture the completed frame and publish events.
nonisolated extension ScreenSwitchState {
    func command(_ action: TerminalModes.Command, mode: TerminalMode,
                 configuredBlink: Bool, context captureContext: UnsafeMutableRawPointer?, capture: ModeCapture?) -> ModeCommandResult {
        var currentModes = TerminalModes(modes.pointee)
        let surface = capture != nil
        let (effect, enabled) = currentModes.transition(action, mode: mode, surface: surface, configuredBlink: configuredBlink)
        // Capture the old frame before publishing the synchronized-output bit.
        if effect == .startSynchronizedOutput { capture!(captureContext!) }
        modes.pointee = currentModes.storage
        switch effect {
        case .homeCursor:
            ActiveScreenCursor(cursor: current.cursor, access: access).move(.cursorPos, geometry: geometry, modes: modes.pointee.values, first: 1, second: 1)
        case .resetMargins:
            geometry.pointee.scrolling_region.left = 0
            geometry.pointee.scrolling_region.right = geometry.pointee.cols - 1
        case .alternateLegacy, .alternate, .alternateSaveCursor:
            return .init(.none, enabled, screenStatus: apply(mode, enabled: enabled))
        case .cursor:
            if enabled {
                current.save(modes.pointee)
            } else {
                let active = ActiveScreenCursor(cursor: current.cursor, access: access)
                current.savedValue.restore(active, charset: current.charset, modes: modes, geometry: geometry.pointee)
            }
        case .columns, .sizeReport, .visibilityReport: return .init(effect, enabled)
        case .redrawColors, .resizeToWindow, .linefeed, .focusReport, .mouseShape:
            if surface { return .init(effect, enabled) }
        case .startSynchronizedOutput: return .init(effect, enabled)
        case .none: break
        }
        return .init()
    }
}

private nonisolated extension ModeCommandResult {
    init(_ effect: TerminalModes.Effect, _ enabled: Bool, screenStatus: Int8 = 0) {
        self.init(effect: effect.rawValue, enabled: enabled, screen_status: screenStatus)
    }
}

nonisolated extension TerminalModes {
    // Work on a copy until the caller can commit the entire transition.
    mutating func transition(_ action: Command, mode: TerminalMode, surface: Bool, configuredBlink: Bool) -> (Effect, Bool) {
        let mask = mode.mask
        if action == .saveMode {
            _ = update(.save, mask: mask, enabled: false)
            return (.none, false)
        }
        let enabled = action == .restoreMode ? saved & mask != 0 : action == .setMode
        if surface, mode == .synchronizedOutput {
            let capture = enabled && values & mask == 0
            _ = update(.set, mask: mask, enabled: enabled)
            return (capture ? .startSynchronizedOutput : .none, enabled)
        }
        if surface, configuredBlink, mode == .cursorBlinking {
            // XTRESTORE writes the register even with an explicit blink preference.
            if action == .restoreMode { _ = update(.set, mask: mask, enabled: enabled) }
            return (.none, enabled)
        }
        return (apply(mode, mask: mask, enabled: enabled), enabled)
    }
}

nonisolated extension TerminalGrid {
    enum ModeResult {
        case capture, alternate(TerminalMode, Bool), columns(Bool), resizeToWindow
        case applied, cursor(Bool), mouse(Bool), linefeed(Bool), size, visibility(Bool), focus(Bool)
    }

    func applyRegister(_ command: VTCSICommand) {
        switch command.operation {
        case .modifyKeyFormat:
            state.pointee.flags &= ~TerminalGridFlags.modifyOtherKeys
            if command.first == 5 { state.pointee.flags |= TerminalGridFlags.modifyOtherKeys }
        case .mouseShiftCapture:
            state.pointee.flags &= ~TerminalGridFlags.shiftCapture
            state.pointee.flags |= command.first == 0 ? 1 << 3 : 2 << 3
        case .activeStatusDisplay: state.pointee.status_display = UInt8(command.first)
        default: preconditionFailure("Unexpected CSI register")
        }
    }

    func homeCursor() {
        let active = activeStorage.activeCursor
        active.move(.cursorPos, geometry: geometry, modes: modes.pointee.values, first: 1, second: 1)
    }

    func applyMode(_ operation: VTCSICommand.Operation, mode: TerminalMode) -> ModeResult {
        let action: TerminalModes.Command = switch operation {
        case .saveMode: .saveMode
        case .restoreMode: .restoreMode
        case .setMode: .setMode
        case .resetMode: .resetMode
        default: preconditionFailure("Unexpected mode operation")
        }
        var next = TerminalModes(modes.pointee)
        let (effect, enabled) = next.transition(action, mode: mode, surface: true, configuredBlink: cursor.pointee.default_blink != 2)
        if effect == .startSynchronizedOutput { return .capture }
        modes.pointee = next.storage
        switch effect {
        case .alternateLegacy, .alternate, .alternateSaveCursor: return .alternate(mode, enabled)
        case .columns: return .columns(enabled)
        case .resizeToWindow: return .resizeToWindow
        case .homeCursor: homeCursor()
        case .resetMargins:
            geometry.pointee.scrolling_region.left = 0
            geometry.pointee.scrolling_region.right = geometry.pointee.cols - 1
        case .redrawColors: state.pointee.flags |= TerminalGridFlags.reverseColors
        case .cursor: return .cursor(enabled)
        case .mouseShape: return .mouse(enabled)
        case .linefeed: return .linefeed(enabled)
        case .sizeReport: return .size
        case .visibilityReport: return .visibility(state.pointee.flags & TerminalGridFlags.visible != 0)
        case .focusReport: return .focus(state.pointee.flags & TerminalGridFlags.focused != 0)
        default: break
        }
        return .applied
    }
}
