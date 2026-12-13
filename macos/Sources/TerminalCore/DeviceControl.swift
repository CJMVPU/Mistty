// A stream owns one parser. A read stops at each notification so its strings
// can borrow the original bytes until the consumer returns.
nonisolated struct DeviceControl {
    let state: UnsafeMutablePointer<DeviceControlStorage>
    let allocator: UnsafeMutableRawPointer
    let resize: DeviceControlResize

    enum Phase: UInt8 { case inactive, ignore, capabilities, status, tmuxIdle, notification, block, broken }
    enum Event: UInt8 {
        case none, capabilities, status, enter, exit, blockEnd, blockError, output, sessionChanged, sessionsChanged,
             layoutChange, windowAdd, windowRenamed, windowPaneChanged, clientDetached, clientSessionChanged,
             unknownNotification, malformedNotification, capacityFailure, unsupportedHook
    }

    private var phase: Phase {
        get { .init(rawValue: state.pointee.phase)! }
        nonmutating set {
            state.pointee.phase = newValue.rawValue
            state.pointee.accepts_literal = newValue == .capabilities || newValue == .notification || newValue == .block
            state.pointee.literal_stop = newValue == .capabilities ? 256 : 0x0a
        }
    }

    private func discard(_ next: Phase) {
        if state.pointee.bytes != nil { _ = resize(allocator, state, 0) }
        state.pointee.count = 0
        phase = next
    }

    func begin(_ intermediates: UnsafeBufferPointer<UInt8>, params: UnsafeBufferPointer<UInt16>, final: UInt8) -> Event {
        phase = .ignore
        if intermediates.isEmpty && final == 0x70 && params.count == 1 && params[0] == 1000 {
            guard resize(allocator, state, 128) else { return .capacityFailure }
            phase = .tmuxIdle
            return .enter
        }
        guard intermediates.count == 1, final == 0x71 else { return .unsupportedHook }
        switch intermediates[0] {
        case 0x2b:
            guard resize(allocator, state, 128) else { return .capacityFailure }
            phase = .capabilities
        case 0x24: phase = .status
        default: return .unsupportedHook
        }
        return .none
    }

    private func append(_ bytes: UnsafeBufferPointer<UInt8>, limit: Int) -> Bool {
        guard bytes.count <= limit - state.pointee.count else { return false }
        let needed = state.pointee.count + bytes.count
        if needed > state.pointee.capacity && !resize(allocator, state, needed) { return false }
        if let source = bytes.baseAddress, !bytes.isEmpty {
            (state.pointee.bytes! + state.pointee.count).update(from: source, count: bytes.count)
        }
        state.pointee.count = needed
        return true
    }

    private func overflow(_ event: UnsafeMutablePointer<DeviceControlEvent>, consumed: Int) -> Int {
        discard(.ignore)
        event.pointee.kind = Event.capacityFailure.rawValue
        return consumed
    }

    func read(_ bytes: UnsafeBufferPointer<UInt8>, limit: Int, event: UnsafeMutablePointer<DeviceControlEvent>) -> Int {
        event.pointee.kind = Event.none.rawValue
        switch phase {
        case .inactive, .ignore, .broken: break
        case .status:
            for byte in bytes {
                switch state.pointee.count {
                case 0: state.pointee.status.0 = byte
                case 1: state.pointee.status.1 = byte
                default: return overflow(event, consumed: bytes.count)
                }
                state.pointee.count += 1
            }
        case .capabilities:
            if !append(bytes, limit: limit) { return overflow(event, consumed: bytes.count) }
        case .tmuxIdle, .notification, .block:
            return readTmux(bytes, limit: limit, event: event)
        }
        return bytes.count
    }

    private func readTmux(_ bytes: UnsafeBufferPointer<UInt8>, limit: Int, event: UnsafeMutablePointer<DeviceControlEvent>) -> Int {
        var cursor = 0
        while cursor < bytes.count {
            guard state.pointee.count < limit else { return overflow(event, consumed: bytes.count) }
            if phase == .tmuxIdle {
                guard bytes[cursor] == 0x25 else {
                    discard(.broken)
                    event.pointee.kind = Event.exit.rawValue
                    return cursor + 1
                }
                state.pointee.count = 0
                phase = .notification
            }
            let end = bytes[cursor...].firstIndex(of: 0x0a) ?? bytes.endIndex
            guard append(.init(rebasing: bytes[cursor..<end]), limit: limit) else { return overflow(event, consumed: bytes.count) }
            if end == bytes.endIndex { return end }
            guard state.pointee.count < limit else { return overflow(event, consumed: bytes.count) }
            cursor = end + 1
            let data = UnsafeBufferPointer(start: state.pointee.bytes!, count: state.pointee.count)
            if phase == .block {
                if let result = TmuxControl.blockEnd(data, lineStart: state.pointee.line_start) {
                    event.pointee = result
                    phase = .tmuxIdle
                    return cursor
                }
                var newline: UInt8 = 0x0a
                let written = withUnsafePointer(to: &newline) { append(.init(start: $0, count: 1), limit: limit) }
                guard written else { return overflow(event, consumed: bytes.count) }
                state.pointee.line_start = state.pointee.count
            } else {
                let line = TmuxControl(data)
                if line.isBegin {
                    state.pointee.count = 0
                    state.pointee.line_start = 0
                    phase = .block
                } else {
                    let result = line.notification()
                    event.pointee = result
                    phase = .tmuxIdle
                    let kind = Event(rawValue: result.kind)!
                    switch kind {
                    case .none, .unknownNotification, .malformedNotification, .sessionsChanged, .windowAdd, .windowPaneChanged: state.pointee.count = 0
                    default: break
                    }
                    if kind != .none { return cursor }
                }
            }
        }
        return cursor
    }

    func finish(_ event: UnsafeMutablePointer<DeviceControlEvent>) {
        let result: Event
        switch phase {
        case .capabilities:
            // Move the buffer to the completed query. The caller owns it across the next hook.
            let bytes = state.pointee.bytes!
            for i in 0..<state.pointee.count where bytes[i] >= 0x61 && bytes[i] <= 0x7a { bytes[i] -= 0x20 }
            result = .capabilities
            phase = .inactive
        case .status:
            let length = state.pointee.count
            event.pointee.id = withUnsafeBytes(of: state.pointee.status) {
                UInt(TerminalStatusString(.init(start: $0.baseAddress!.assumingMemoryBound(to: UInt8.self), count: length)).rawValue)
            }
            discard(.inactive)
            result = .status
        case .tmuxIdle, .notification, .block, .broken: discard(.inactive); result = .exit
        case .inactive, .ignore: discard(.inactive); result = .none
        }
        event.pointee.kind = result.rawValue
    }
}
