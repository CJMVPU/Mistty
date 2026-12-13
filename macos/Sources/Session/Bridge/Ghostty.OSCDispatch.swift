import GhosttyKit

nonisolated extension SessionVTDispatch {
    private struct MetadataDelivery {
        let events: SessionEvents
        let publication: SessionGrid
    }

    private func metadata(_ field: OSCMetadata.Field, _ bytes: UnsafeBufferPointer<UInt8>, publication: SessionGrid) {
        var delivery = MetadataDelivery(events: events, publication: publication)
        withUnsafeMutablePointer(to: &delivery) { pointer in
            let state = OSCMetadata(buffers: grid.buffers, explicit_title: decoder.pointer(to: \.seenTitle)!, context: pointer) { raw, kind, start, count in
                let delivery = raw!.assumingMemoryBound(to: MetadataDelivery.self).pointee
                let copy = Self.terminated(.init(start: start, count: count), limit: count)
                let title = kind == OSCMetadata.Field.title.rawValue
                delivery.events.post(title ? .title(copy) : .directory(copy), publication: delivery.publication)
            }
            let result = state.apply(field, bytes: bytes.baseAddress!, count: bytes.count)
            if result != .success { Ghostty.logger.warning("Terminal metadata update returned \(result.rawValue)") }
        }
    }

    private static func terminated(_ bytes: UnsafeBufferPointer<UInt8>, limit: Int) -> [UInt8] {
        var length = min(limit, bytes.count)
        while length > 0, length < bytes.count, bytes[length] & 0xc0 == 0x80 { length -= 1 }
        var copy = Array(bytes.prefix(length))
        copy.append(0)
        return copy
    }

    func osc(_ bytes: UnsafePointer<UInt8>, _ count: Int, end: UInt8?, publication: SessionGrid, ground: Ground) {
        var diagnostics = ghostty_osc_callbacks_s(warn: { code, _, _, _ in
            guard let warning = OSCWarning(rawValue: code) else { return }
            Ghostty.logger.warning("OSC parser warning \(String(describing: warning), privacy: .public)")
        }, debug_iterm: false)
        let receiver = OSCReceiver(capture, allowsAllocation: true, callbacks: &diagnostics)
        if count > 0 { receiver.consume(.init(start: bytes, count: count), limit: capture.pointee.max_allocating_bytes) }
        guard let end else { return }
        capture.pointee.native_colors = true
        let result = receiver.completed(debugITerm: false)
        var value = result.value
        let action = receiver.streamAction(result, value: &value)
        func data(_ offset: Int, _ length: Int) -> UnsafeBufferPointer<UInt8> {
            .init(start: offset < 0 ? nil : receiver.buffer + offset, count: length)
        }
        let first = data(result.firstStart, result.firstCount)
        let second = data(result.secondStart, result.secondCount)
        switch action {
        case .ignore, .ignoredIcon, .unsupported, .kittyDnd: break
        case .invalidTitle: Ghostty.logger.warning("Ignoring invalid UTF-8 in window title")
        case .unknownMouse: Ghostty.logger.warning("Ignoring unknown terminal mouse shape")
        case .windowTitle, .reportPwd:
            metadata(action == .windowTitle ? .title : .directory, first, publication: publication)
        case .mouseShape:
            setMouseShape(.init(rawValue: UInt32(value)), publication: publication)
        case .progressReport:
            events.progress(.init(rawValue: UInt32(value)), percent: Int8(result.extra), publication: publication)
        case .showDesktopNotification:
            let title = Self.terminated(first, limit: 63)
            let body = Self.terminated(second, limit: 255)
            events.post(.notification(title, body), publication: publication)
        case .startHyperlink, .endHyperlink:
            let active = grid.activeStorage.activeCursor
            if action == .endHyperlink { active.endLink(); return }
            let uri = first
            let id = second
            let input = PageHyperlinkInput(uri: uri.baseAddress, uri_length: uri.count, explicit_id: id.baseAddress,
                                           id_length: id.count, implicit_id: 0)
            if active.beginLink(input) != .success { Ghostty.logger.warning("Could not store terminal hyperlink") }
        case .colorOperation, .kittyColorReport:
            applyColors(bell: end == 7, publication: publication)
        case .semanticPrompt:
            let command = TerminalPromptAction(rawValue: UInt8(value))!
            let options = first
            if command == .output { events.post(.commandStarted, publication: publication) }
            if command == .endCommand { events.post(.commandEnded(TerminalPromptOption.status(options)), publication: publication) }
            if !grid.prompt(command, options: options, freshLine: { ground(.freshLine) != 0 }) {
                Ghostty.logger.warning("Unable to advance the shell prompt")
            }
        case .clipboardContents:
            let destination: ghostty_clipboard_e = switch value {
            case 115: GHOSTTY_CLIPBOARD_SELECTION
            case 112: GHOSTTY_CLIPBOARD_PRIMARY
            default: GHOSTTY_CLIPBOARD_STANDARD
            }
            let read = first.count == 1 && first[0] == UInt8(ascii: "?")
            events.post(read ? .readSelection(destination) : .writeSelection(destination, Array(first)), publication: publication)
        case .kittyClipboard:
            switch decoder.pointee.clipboard.consume(first, payload: second, bell: end == 7,
                                                     writable: settings.current.writable,
                                                     limit: settings.current.clipboardLimit, grants: events.clipboardGrants) {
            case .reply(let data)?: sendResponse(Array(data), publication: publication)
            case .request(let request)?: events.post(.kittyClipboard(request), publication: publication)
            case nil: break
            }
        }
    }

    private struct ColorOutput {
        let events: SessionEvents
        let publication: SessionGrid
        var bytes: [UInt8] = []
    }

    // Apply the entire batch in wire order. An oversized xterm response aborts
    // the rest of the batch without publishing a partial reply. OSC 21 grows.
    private func applyColors(bell: Bool, publication: SessionGrid) {
        let words = capture.pointer(to: \.colors)!
        let count = words.pointee.count
        guard count > 0 else { return }
        let local = UnsafeRawPointer(words.pointer(to: \.local)!).assumingMemoryBound(to: UInt64.self)
        let source = words.pointee.heap.map { UnsafePointer($0) } ?? local
        let state = grid.state
        var output = ColorOutput(events: events, publication: publication)
        let success = withUnsafeMutablePointer(to: &output) { pointer in
            var batch = TerminalColorBatchStorage()
            batch.context = UnsafeMutableRawPointer(pointer)
            batch.palette = grid.colors
            batch.modified = UnsafeMutableRawPointer(state.pointer(to: \.colors.palette.mask)!).assumingMemoryBound(to: UInt64.self)
            batch.original = UnsafePointer(state.pointer(to: \.colors.palette.original)!)
            batch.foreground = state.pointer(to: \.colors.foreground)
            batch.background = state.pointer(to: \.colors.background)
            batch.cursor = state.pointer(to: \.colors.cursor)
            batch.flags = state.pointer(to: \.flags)
            batch.palette_dirty_mask = TerminalGridFlags.palette
            batch.append = { context, data, size in
                context!.assumingMemoryBound(to: ColorOutput.self).pointee.bytes.append(contentsOf: UnsafeBufferPointer(start: data, count: size))
                return true
            }
            batch.append_xterm = { context, data, size, _, _ in
                let out = context!.assumingMemoryBound(to: ColorOutput.self)
                guard size <= 1024 - out.pointee.bytes.count else { return false }
                out.pointee.bytes.append(contentsOf: UnsafeBufferPointer(start: data, count: size))
                return true
            }
            batch.changed = { context, slot, rgb in
                let out = context!.assumingMemoryBound(to: ColorOutput.self)
                out.pointee.events.color(slot, rgb: rgb, publication: out.pointee.publication)
            }
            return applyTerminalColors(&batch, capture.pointee.selector, settings.current.colorDepth, bell, source, count)
        }
        if success, !output.bytes.isEmpty { sendResponse(output.bytes, publication: publication) }
    }
}
