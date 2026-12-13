// Each screen retains an independent, bounded Kitty keyboard protocol stack.
nonisolated extension KeyboardFlagStack {
    enum Operation: UInt8 { case replace, union, subtract, push, pop }

    mutating func update(_ operation: Operation, value: UInt) {
        var slot = Int(index)
        withUnsafeMutableBytes(of: &flags) { bytes in
            let mask = bytes.count - 1
            switch operation {
            case .replace: bytes[slot] = UInt8(value)
            case .union: bytes[slot] |= UInt8(value)
            case .subtract: bytes[slot] &= ~UInt8(value)
            case .push:
                slot = (slot + 1) & mask
                bytes[slot] = UInt8(value)
            case .pop:
                if value >= UInt(bytes.count) {
                    bytes.initializeMemory(as: UInt8.self, repeating: 0)
                    slot = 0
                    return
                }
                for _ in 0..<value {
                    bytes[slot] = 0
                    slot = (slot - 1) & mask
                }
            }
        }
        index = UInt8(slot)
    }

    var current: UInt8 { withUnsafeBytes(of: flags) { $0[Int(index)] } }
}

nonisolated extension TerminalScalarWriter {
    func applyControl(_ command: VTControlCommand, batch: GroundTextBatch) {
        let native = batch.native.pointee
        let edit = native.edit
        let charset = screen.pointee.charset!
        switch command.operation {
        case .carriageReturn, .backspace:
            active.move(command.operation == .backspace ? .cursorLeft : .carriageReturn,
                        geometry: edit.geometry, modes: edit.modes, first: 1, second: 0)
        case .horizontalTab:
            edit.apply(.init(kind: .tabMove, operation: 1, first: 1))
        case .tabSet:
            edit.apply(.init(kind: .tabSet, operation: 1))
        case .configureCharset, .invokeCharset:
            let change: ScreenCharset.Change = command.operation == .configureCharset ? .designate :
                command.singleShift ? .single : command.rightBank ? .lockGR : .lockGL
            charset.pointee = ScreenCharset.change(charset.pointee, change, slot: UInt16(command.slot), set: UInt16(command.charset))
        case .saveCursor:
            native.has_saved.pointee = true
            native.saved.pointee = .init(cursor: cursor.pointee, charset: charset.pointee, modes: native.modes.pointee)
        case .restoreCursor:
            (native.has_saved.pointee ? native.saved.pointee : .initial).restore(active, charset: charset, modes: native.modes, geometry: edit.geometry.pointee)
        case .protectedModeIso, .protectedModeOff:
            edit.apply(.init(kind: .protection, operation: command.operation == .protectedModeIso ? 1 : 0))
        case .decaln:
            edit.terminal_revision.pointee &+= 1
            screen.pointee.failure.pointee = active.alignScreen(geometry: edit.geometry, modes: native.modes, revision: edit.screen_revision).rawValue
        case .reverseIndex:
            _ = TerminalScroll(fields: .init(screen.pointee.scroll)).run(.reverseIndex, count: 1)
        case .index, .linefeed, .nextLine:
            guard advanceLine(softWrap: false) else {
                batch.controls!(batch.stream, screen, batch.scalars, 0, GroundBoundary.linefeed.rawValue)
                return
            }
            if command.operation == .nextLine || (command.operation == .linefeed && native.linefeed_cr) {
                active.move(.carriageReturn, geometry: edit.geometry, modes: edit.modes, first: 0, second: 0)
            }
        default: preconditionFailure("Expected a grid control")
        }
    }

    // These operations can change the margins, cursor or screen state. End
    // the borrow before the next batch so cached row and mode data stay valid.
    func applyCommand(_ command: VTCSICommand, batch: GroundTextBatch) {
        let native = batch.native.pointee
        let value = UInt(command.first)
        switch command.operation {
        case .insertLines, .deleteLines, .scrollUp, .scrollDown:
            let operation: TerminalScroll.Operation = switch command.operation {
            case .insertLines: .insert
            case .deleteLines: .delete
            case .scrollUp: .up
            default: .down
            }
            if !TerminalScroll(fields: .init(screen.pointee.scroll)).run(operation, count: value) {
                batch.controls!(batch.stream, screen, batch.scalars, 0, GroundBoundary.linefeed.rawValue)
            }
        case .topAndBottomMargin, .leftAndRightMargin, .leftAndRightMarginAmbiguous:
            if command.operation == .leftAndRightMarginAmbiguous && !native.modes.pointee.enabled(.enableLeftAndRightMargin) {
                applyControl(.init(operation: .saveCursor), batch: batch)
                return
            }
            active.move(command.operation == .topAndBottomMargin ? .topAndBottomMargin : .leftAndRightMargin,
                        geometry: native.edit.geometry, modes: native.edit.modes, first: value, second: UInt(command.second))
        case .restoreCursor: applyControl(.init(operation: .restoreCursor), batch: batch)
        case .printRepeat:
            native.edit.terminal_revision.pointee &+= 1
            if native.previous != .max { repeatScalar(native.previous, count: value) }
        case .cursorStyle:
            native.preferences.pointee.update(.select, value: UInt8(value), cursor: cursor, modes: native.modes)
        case .kittyKeyboardSet: native.keyboard.pointee.update(.replace, value: value)
        case .kittyKeyboardSetOr: native.keyboard.pointee.update(.union, value: value)
        case .kittyKeyboardSetNot: native.keyboard.pointee.update(.subtract, value: value)
        case .kittyKeyboardPush: native.keyboard.pointee.update(.push, value: value)
        case .kittyKeyboardPop: native.keyboard.pointee.update(.pop, value: value)
        default: preconditionFailure("Expected a grid command")
        }
    }
}
