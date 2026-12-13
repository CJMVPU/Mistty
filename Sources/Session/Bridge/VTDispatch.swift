import Synchronization

/// Consumes one completed native decoder transition while the PTY input and
/// current screen are locked. Only effects that need backend resources leave here.
nonisolated struct SessionVTDispatch {
    enum GroundInput {
        case bytes(UnsafePointer<UInt8>, Int, UnsafeMutablePointer<UInt32>)
        case items(UnsafePointer<VTBatchItem>, Int)
        case control(VTControlCommand)
        case freshLine
        case imageMove(KittyCursorMove)
        case command(VTCSICommand)
        case erase(VTCSICommand, TerminalGrid)
        case query(VTQuery, UInt16, UnsafeMutablePointer<SessionIOCommand>)
    }
    typealias Ground = (GroundInput) -> Int
    let decoder: UnsafeMutablePointer<SessionDecoder>
    let grid: TerminalGrid
    let settings: SessionSettings
    private var modes: UnsafeMutablePointer<TerminalModeStorage> { grid.modes }
    unowned let worker: SessionWorker
    let events: SessionEvents
    let strings: SessionControlStrings
    private enum Diagnostic: Hashable { case control, escape, csi, mode }
    private static let warned = Mutex([Diagnostic: Set<UInt16>]())

    private var slots: UnsafePointer<UInt16> {
        (UnsafeRawPointer(decoder.pointer(to: \.header)!) + MemoryLayout<VTHeader>.offset(of: \.slots)!).assumingMemoryBound(to: UInt16.self)
    }

    var capture: UnsafeMutablePointer<OSCStorage> {
        (UnsafeMutableRawPointer(decoder) + MemoryLayout<SessionDecoder>.offset(of: \.capture)!).assumingMemoryBound(to: OSCStorage.self)
    }

    func apply(_ token: inout VTToken, bytes: UnsafeBufferPointer<UInt8>, items: UnsafeMutablePointer<VTBatchItem>,
               publication: SessionGrid, ground: Ground) {
        if token.short_count > 0 {
            batch(items, count: Int(token.short_count), publication: publication, ground: ground)
            return
        }
        let input = bytes.baseAddress!
        let last = input + (bytes.count - 1)
        let payload = input + token.start
        let length = bytes.count - token.start
        if token.string_kind != 0 {
            let count = length - Int(token.terminator_length)
            let ending = count == length ? nil : payload[count]
            if token.string_kind == 1 {
                if token.string_start { OSCReceiver.reset(capture, keepColorCache: true) }
                osc(payload, count, end: ending, publication: publication, ground: ground)
            } else {
                if token.string_start { strings.startAPC() }
                if count > 0 { strings.readAPC(payload, count) }
                if ending != nil { finishAPC(terminated: true, publication: publication, ground: ground) }
            }
            return
        }
        let transition = token.transition
        let action = VTStateMachine.Action(rawValue: UInt8(transition >> 4 & 15))!
        switch action {
        case .csiDispatch:
            let params = UnsafeBufferPointer(start: slots, count: VTParameters(word: decoder.pointee.header.parameters).count)
            if token.rendition_count > 0 {
                let count = Int(token.rendition_count)
                withUnsafeBytes(of: &token.rendition) { words in
                    self.renditions(words.bindMemory(to: UInt32.self).prefix(count), items: items, ground: ground)
                }
            } else { command(token.command, final: last.pointee, params: params, publication: publication, ground: ground) }
            return
        case .put:
            strings.readDCS(payload, length) { sendResponse($0, publication: publication) }
            return
        case .apcPut: strings.readAPC(payload, length); return
        case .oscPut: osc(payload, length, end: nil, publication: publication, ground: ground); return
        default: break
        }
        if token.control_effect != 0 {
            if token.control_effect == 1 {
                control(.execute(last.pointee), byte: last.pointee, publication: publication, ground: ground)
            } else {
                TerminalRuntime.logger.warning("Invalid VT header at byte \(last.pointee)")
            }
            return
        }
        switch VTStateMachine.Exit(rawValue: UInt8(transition >> 8 & 3))! {
        case .none: break
        case .oscDispatch: osc(last, 0, end: last.pointee, publication: publication, ground: ground)
        case .dcsUnhook: finishDCS(publication: publication, ground: ground)
        case .apcEnd:
            let ended = last.pointee == 0x1b || last.pointee == 0x9c
            finishAPC(terminated: ended, publication: publication, ground: ground)
        }
        switch action {
        case .escDispatch:
            let header = decoder.pointee.header
            let prefix: VTControlCommand.Intermediate = switch header.intermediate_count {
            case 0: .none
            case 1: .init(byte: header.intermediates[0])
            default: .unsupported
            }
            control(.escape(final: last.pointee, intermediate: prefix), byte: last.pointee, origin: .escape,
                    publication: publication, ground: ground)
        case .execute: control(.execute(last.pointee), byte: last.pointee, publication: publication, ground: ground)
        case .none, .ignore: break
        default: preconditionFailure("Unexpected decoder action in an escape sequence")
        }
        switch VTStateMachine.Entry(rawValue: UInt8(transition >> 10 & 7))! {
        case .none: break
        case .oscStart: OSCReceiver.reset(capture, keepColorCache: true)
        case .apcStart: strings.startAPC()
        case .dcsHook:
            let header = decoder.pointer(to: \.header)!
            let params = UnsafeBufferPointer(start: slots, count: VTParameters(word: header.pointee.parameters).count)
            let prefix = UnsafeRawPointer(header) + MemoryLayout<VTHeader>.offset(of: \.intermediates)!
            strings.beginDCS(.init(start: prefix.assumingMemoryBound(to: UInt8.self), count: Int(header.pointee.intermediate_count)),
                             params: params, final: last.pointee)
        case .clear: preconditionFailure("Header clearing belongs to the decoder")
        }
    }

    func groundControl(_ scalar: UInt32, publication: SessionGrid) {
        guard scalar < 32 else { warn(.control, key: 0x80); return }
        let byte = UInt8(scalar)
        control(.execute(byte), byte: byte, publication: publication) { _ in
            preconditionFailure("Inline ground controls must be consumed by the writer")
        }
    }

    private func control(_ command: VTControlCommand, byte: UInt8, origin: Diagnostic = .control,
                         publication: SessionGrid, ground: Ground) {
        switch command.operation {
        case .ignore: break
        case .invalid: warn(origin, key: UInt16(byte))
        case .keypadApplication, .keypadNumeric:
            modes.pointee.set(.keypadKeys, enabled: command.operation == .keypadApplication)
        case .deviceAttributes: query(.attributes, number: 0, publication: publication, ground: ground)
        case .fullReset:
            TerminalGrid.reset(grid.state, lifetime: grid.lifetime)
            decoder.pointee.clipboard.reset()
            events.clipboardGrants.reset()
            setTrackingMouse(false, publication: publication)
            var reply = SessionIOCommand()
            reply.kind = SessionIOOperation.colorSchemeReport
            write(&reply, publication: publication)
            events.send(AppEventKind.progress, publication: publication)
        case .enquiry:
            // Own the reply before yielding the lock to a configuration reload.
            let text = settings.current.enquiry
            if var reply = SessionIOCommand.write(count: text.count, fill: { $0.update(from: text, count: text.count) }) {
                write(&reply, publication: publication)
            }
        case .bell: events.send(AppEventKind.bell, publication: publication)
        default: _ = ground(.control(command))
        }
    }

    private func warn(_ kind: Diagnostic, key: UInt16) {
        let first = Self.warned.withLock { seen in
            guard seen[kind, default: []].count < 16 else { return false }
            return seen[kind, default: []].insert(key).inserted
        }
        if first { TerminalRuntime.logger.warning("Unsupported VT \(String(describing: kind)): \(key)") }
    }

    private func batch(_ items: UnsafePointer<VTBatchItem>, count: Int, publication: SessionGrid, ground: Ground) {
        var index = 0
        while index < count {
            let start = index
            while index < count && items[index].supportsNativeEdit { index += 1 }
            if index > start { _ = ground(.items(items + start, index - start)) }
            guard index < count else { break }
            let short = items[index].value.command
            if short.final_byte == 0x6d && short.prefix == 0 {
                TerminalRuntime.logger.warning("Unknown SGR attribute: \(short.parameter)")
            } else {
                var param = short.parameter
                withUnsafePointer(to: &param) {
                    command(short.command, final: short.final_byte, params: .init(start: $0, count: short.parameter == .max ? 0 : 1),
                            publication: publication, ground: ground)
                }
            }
            index += 1
        }
    }

    private func renditions(_ words: Slice<UnsafeBufferPointer<UInt32>>, items: UnsafeMutablePointer<VTBatchItem>, ground: Ground) {
        var count = 0
        for word in words {
            if word & 255 == Rendition.unknown.rawValue {
                if count > 0 {
                    _ = ground(.items(items, count))
                    count = 0
                }
                let start = Int(word >> 8 & 255)
                let parameters = UnsafeBufferPointer(start: slots + start, count: Int(word >> 16 & 255))
                TerminalRuntime.logger.warning("Unknown SGR attribute: \(String(describing: Array(parameters)))")
            } else {
                items[count] = VTBatchItem()
                items[count].value.command.final_byte = 0x6d
                items[count].value.command.rendition = word
                count += 1
            }
        }
        if count > 0 { _ = ground(.items(items, count)) }
    }

    private func command(_ word: UInt64, final: UInt8, params: UnsafeBufferPointer<UInt16>,
                         publication: SessionGrid, ground: Ground) {
        let command = VTCSICommand(encoded: word)
        if command.edit != nil {
            var item = VTBatchItem()
            item.value.command.command = word
            withUnsafePointer(to: &item) { _ = ground(.items($0, 1)) }
            return
        }
        switch command.operation {
        case .invalid: warn(.csi, key: UInt16(final))
        case .insertLines, .deleteLines, .scrollUp, .scrollDown, .printRepeat, .cursorStyle, .restoreCursor,
             .topAndBottomMargin, .leftAndRightMargin, .leftAndRightMarginAmbiguous,
             .kittyKeyboardPush, .kittyKeyboardPop, .kittyKeyboardSet, .kittyKeyboardSetOr, .kittyKeyboardSetNot:
            _ = ground(.command(command))
        case .deviceStatus:
            let number = command.first | (command.second == 0 ? 0 : 0x8000)
            guard command.first < 0x8000, TerminalDeviceStatus(rawValue: number) != nil else {
                warn(.csi, key: command.first)
                return
            }
            query(.status, number: number, publication: publication, ground: ground)
        case .deviceAttributes: query(.attributes, number: command.first, publication: publication, ground: ground)
        case .kittyKeyboardQuery: query(.keyboard, number: 0, publication: publication, ground: ground)
        case .sizeReport where command.first < 3: query(.size, number: command.first, publication: publication, ground: ground)
        case .requestMode:
            var reply = SessionIOCommand()
            reply.kind = SessionIOOperation.writeSmall
            let count = withUnsafeMutableBytes(of: &reply.payload.small) {
                terminalModeReply(command.first, command.second != 0, modes.pointee.values, true, $0.bindMemory(to: UInt8.self).baseAddress!)
            }
            reply.flags = UInt8(count)
            write(&reply, publication: publication)
        case .saveMode, .restoreMode, .setMode, .resetMode:
            for raw in params {
                guard let mode = TerminalMode.lookup(number: raw, ansi: command.first != 0) else {
                    warn(.mode, key: raw)
                    continue
                }
                let result = grid.applyMode(command.operation, mode: mode)
                publishMode(result, publication: publication, ground: ground)
            }
        case .modifyKeyFormat, .activeStatusDisplay, .mouseShiftCapture: grid.applyRegister(command)
        case .titlePush, .titlePop: break
        case .eraseDisplayBelow, .eraseDisplayAbove, .eraseDisplayComplete, .eraseDisplayScrollback, .eraseDisplayScrollComplete:
            if ground(.erase(command, grid)) != 0 { TerminalRuntime.logger.warning("Scroll clear failed, used a full display clear") }
        case .sizeReport: events.send(AppEventKind.titleReport, publication: publication)
        case .xtversion: query(.version, number: 0, publication: publication, ground: ground)
        default: warn(.csi, key: UInt16(final))
        }
    }

    // Finish copying variable-length replies before releasing the screen borrow.
    // Version reports allow 282 bytes of text plus the DCS envelope.
    private static let version = Array(("mistty " + NativeBuild.version).utf8)

    private static func longReply(_ kind: VTQuery, number: UInt16, state: QueryState, reply: inout SessionIOCommand) -> Int {
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 288) { bytes in
            let answer = kind.answer(number: number, ansi: false, state: state, output: bytes)
            guard answer.effect == QueryEffect.bytes.rawValue, answer.length <= bytes.count,
                  let command = SessionIOCommand.write(count: answer.length, fill: {
                      $0.update(from: bytes.baseAddress!, count: answer.length)
                  }) else { return 0 }
            reply = command
            return 1
        }
    }

    static func prepareReply(_ kind: VTQuery, number: UInt16, state: QueryState, reply: inout SessionIOCommand) -> Int {
        if kind == .statusString { return longReply(kind, number: number, state: state, reply: &reply) }
        if kind == .version {
            return version.withUnsafeBufferPointer { text in
                var versionState = state
                versionState.text = text.baseAddress
                versionState.length = text.count
                return longReply(kind, number: number, state: versionState, reply: &reply)
            }
        }
        let result = withUnsafeMutableBytes(of: &reply.payload.small) { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            let answer = kind.answer(number: number, ansi: false, state: state, output: bytes)
            if let stable = answer.stable {
                precondition(answer.length <= bytes.count)
                bytes.baseAddress!.update(from: stable, count: answer.length)
            }
            return answer
        }
        switch QueryEffect(rawValue: result.effect)! {
        case .bytes:
            precondition(result.length <= MemoryLayout.size(ofValue: reply.payload.small))
            reply.kind = SessionIOOperation.writeSmall
            reply.flags = UInt8(result.length)
        case .size:
            reply.kind = SessionIOOperation.sizeReport
            reply.flags = UInt8(result.length)
        case .color:
            reply.kind = SessionIOOperation.colorSchemeReport
            reply.flags = 1
        case .visibility:
            reply.kind = SessionIOOperation.visibilityReport
            reply.flags = state.visible ? 3 : 2
        case .unsupportedAttributes, .none, .title: return 0
        }
        return 1
    }

    func query(_ kind: VTQuery, number: UInt16, publication: SessionGrid, ground: Ground) {
        var reply = SessionIOCommand()
        let ready = withUnsafeMutablePointer(to: &reply) { ground(.query(kind, number, $0)) }
        if ready != 0 { write(&reply, publication: publication) }
    }

    private func setTrackingMouse(_ enabled: Bool, publication: SessionGrid) {
        setMouseShape(enabled ? ActionMouseShape.default : ActionMouseShape.text, publication: publication)
    }

    func setMouseShape(_ value: ActionMouseShape, publication: SessionGrid) {
        let shape = Int32(value.rawValue)
        guard grid.state.pointee.mouse_shape != shape else { return }
        grid.state.pointee.mouse_shape = shape
        events.send(AppEventKind.mouseShape, shape: value, publication: publication)
    }

    private func publishMode(_ result: TerminalGrid.ModeResult, publication: SessionGrid, ground: Ground) {
        var reply = SessionIOCommand()
        switch result {
        case .applied: return
        case .capture:
            publication.captureFrame(scroll: settings.current.scrollOnOutput)
            modes.pointee.set(.synchronizedOutput, enabled: true)
            reply.kind = SessionIOOperation.startSynchronizedOutput
        case .alternate(let mode, let enabled):
            let status = grid.switchScreen(mode, enabled: enabled) {
                _ = ground(.erase(.init(.eraseDisplayComplete), grid))
            }
            if status != 0 { TerminalRuntime.logger.warning("Alternate screen transition returned \(status)") }
            return
        case .columns(let wide):
            let columns = modes.pointee.selectColumnWidth(wide: wide)
            guard columns != 0, reflow(columns: columns, rows: grid.geometry.pointee.rows) else { return }
            _ = ground(.erase(.init(.eraseDisplayComplete), grid))
            grid.homeCursor()
            return
        case .resizeToWindow:
            let window = publication.window.pointee.grid
            _ = reflow(columns: window.columns, rows: window.rows)
            return
        case .mouse(let enabled):
            setTrackingMouse(enabled, publication: publication)
            return
        case .cursor(let save):
            _ = ground(.control(.init(operation: save ? .saveCursor : .restoreCursor)))
            return
        case .linefeed(let enabled):
            reply.kind = SessionIOOperation.linefeedMode
            reply.flags = enabled ? 1 : 0
        case .size: reply.kind = SessionIOOperation.sizeReport
        case .visibility(let visible):
            reply.kind = SessionIOOperation.visibilityReport
            reply.flags = visible ? 3 : 2
        case .focus(let focused):
            reply.kind = SessionIOOperation.focused
            reply.flags = focused ? 1 : 0
        }
        write(&reply, publication: publication)
    }

    // A DEC column change only affects the grid. Keep window and PTY sizes
    // intact so a subsequent change of mode 40 can restore the current window.
    private func reflow(columns: UInt16, rows: UInt16) -> Bool {
        let request = GridSizeRequest(cols: columns, rows: rows, cell_width: 0, cell_height: 0, has_pixels: false)
        let result = grid.resizeSession(request)
        switch TerminalGridResize.Status(rawValue: result.status)! {
        case .outOfMemory, .invalid:
            TerminalRuntime.logger.error("Terminal column reflow failed")
            return false
        case .resized:
            grid.state.pointee.flags |= TerminalGridFlags.clear
            return true
        case .unchanged: return true
        }
    }

    func write(_ reply: inout SessionIOCommand, publication: SessionGrid) {
        #if MISTTY_TEST_NATIVE
        if let capture = events.capture {
            capture.receive(reply)
            reply.discardPayload()
            return
        }
        #endif
        guard let mailbox = worker.mailbox else { reply.discardPayload(); return }
        let cost: UInt = switch reply.kind {
        case SessionIOOperation.writeSmall: UInt(reply.flags)
        case SessionIOOperation.writeAlloc: UInt(reply.payload.buffer.count)
        default: 0
        }
        if !mailbox.push(&reply, cost: cost, wait: false) {
            worker.notify()
            let accepted = publication.lock.unlocked { mailbox.push(&reply, cost: cost, wait: true) }
            guard accepted else { reply.discardPayload(); return }
        }
        decoder.pointee.pending = true
    }
}

private nonisolated extension VTBatchItem {
    var supportsNativeEdit: Bool {
        if printable { return true }
        let short = value.command
        if short.final_byte == 0x6d && short.prefix == 0 { return short.rendition & 255 != Rendition.unknown.rawValue }
        return VTCSICommand(encoded: short.command).edit != nil
    }
}

private nonisolated extension VTCSICommand {
    init(encoded word: UInt64) {
        self.init(.init(rawValue: UInt8(truncatingIfNeeded: word))!, UInt16(truncatingIfNeeded: word >> 16), UInt16(truncatingIfNeeded: word >> 32))
    }
}
