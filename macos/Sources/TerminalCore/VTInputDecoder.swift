// Each PTY stream owns one header. A read consumes bytes until a handler
// needs to observe an event, the stream reaches ground, or input runs out.
nonisolated struct VTInputDecoder {
    typealias Chart = VTStateMachine
    enum Mode: UInt8 { case parser, scalarStream, bulkStream }
    private enum ControlEffect: UInt8 { case none, execute, excessIntermediates, invalidSeparator }
    let header: UnsafeMutablePointer<VTHeader>
    let token: UnsafeMutablePointer<VTToken>

    private static let table = Chart.State.allCases.flatMap { state in
        (UInt8.min...UInt8.max).map { Chart.transition(from: state, byte: $0) }
    }

    // C fixed arrays are imported as tuples. Only their element pointers
    // escape this conversion, and only for the lifetime of the caller's read.
    private var slots: UnsafeMutablePointer<UInt16> {
        (UnsafeMutableRawPointer(header) + MemoryLayout<VTHeader>.offset(of: \.slots)!).assumingMemoryBound(to: UInt16.self)
    }
    private var intermediates: UnsafeMutablePointer<UInt8> {
        (UnsafeMutableRawPointer(header) + MemoryLayout<VTHeader>.offset(of: \.intermediates)!).assumingMemoryBound(to: UInt8.self)
    }
    private var rendition: UnsafeMutablePointer<UInt32> {
        (UnsafeMutableRawPointer(token) + MemoryLayout<VTToken>.offset(of: \.rendition)!).assumingMemoryBound(to: UInt32.self)
    }

    func read(_ bytes: UnsafePointer<UInt8>, count: Int, mode: Mode) -> Int {
        var index = 0
        var state = Chart.State(rawValue: header.pointee.state)!
        token.pointee.rendition_count = 0
        token.pointee.control_effect = ControlEffect.none.rawValue
        token.pointee.string_kind = 0
        if mode == .bulkStream {
            let stringEnd = readString(bytes, count: count, from: state)
            if stringEnd > 0 { return stringEnd }
            if state == .ground && count >= 2 && bytes[0] == 0x1b && bytes[1] == 0x5b {
                index = 2
                state = .csiEntry
                header.pointee.parameters = 0
                header.pointee.intermediate_count = 0
            } else if state == .escape && bytes[0] == 0x5b {
                index = 1
                state = .csiEntry
                header.pointee.parameters = 0
                header.pointee.intermediate_count = 0
            }
            if state == .csiEntry && index < count {
                let byte = bytes[index]
                if (0x3c...0x3f).contains(byte) {
                    intermediates[0] = byte
                    header.pointee.intermediate_count = 1
                    state = .csiParam
                    index += 1
                } else if byte &- 0x30 < 10 || byte == 0x3b { state = .csiParam }
            }
            if (state == .csiEntry || state == .csiParam) && index < count {
                var parameters = VTParameters(word: header.pointee.parameters)
                if state == .csiParam {
                    index += parameters.scan(bytes + index, count - index, into: slots)
                    header.pointee.parameters = parameters.word
                }
                if index < count && (0x40...0x7e).contains(bytes[index]) {
                    let valid = finish(&parameters, final: bytes[index], csi: true, typed: true)
                    header.pointee.state = Chart.State.ground.rawValue
                    token.pointee.start = index
                    token.pointee.transition = valid ? UInt16(Chart.Action.csiDispatch.rawValue) << 4 : 0
                    return index + 1
                }
            }
            if index == count {
                header.pointee.state = state.rawValue
                token.pointee.start = index
                token.pointee.transition = UInt16(state.rawValue)
                return index
            }
        }
        while index < count {
            let byte = bytes[index]
            let start = index
            let step = Self.table[Int(state.rawValue) * 256 + Int(byte)]
            var action = step.action
            var entry = step.entry
            index += 1
            if mode != .parser, state == .csiParam, byte <= 0x1f || byte == 0x7f {
                switch byte {
                case 0...15: token.pointee.control_effect = ControlEffect.execute.rawValue
                case 0x18, 0x1a: action = .none
                case 0x1b: break
                default: action = .none
                }
            }
            switch action {
            case .collect:
                let used = Int(header.pointee.intermediate_count)
                if used < 4 {
                    intermediates[used] = byte
                    header.pointee.intermediate_count += 1
                } else {
                    // Return at each excess byte so logging preserves its position
                    // relative to subsequent controls and dispatches in this read.
                    token.pointee.control_effect = ControlEffect.excessIntermediates.rawValue
                    token.pointee.start = start
                    token.pointee.transition = UInt16(step.state.rawValue)
                    header.pointee.state = step.state.rawValue
                    return index
                }
                action = .none
            case .param:
                var parameters = VTParameters(word: header.pointee.parameters)
                // CSI and DCS have different colon rules. Consume only a run
                // the chart accepts in this state before handling its final.
                let length = mode == .bulkStream && step.state == .csiParam ? count - start : 1
                index = start + parameters.scan(bytes + start, length, into: slots)
                header.pointee.parameters = parameters.word
                action = .none
            case .csiDispatch:
                if !finishHeader(final: byte, csi: true, typed: mode != .parser) { action = .none }
            case .oscPut, .apcPut, .put:
                if mode == .bulkStream {
                    index = start + Self.payloadLength(bytes + start, count: count - start, action: action)
                }
            default: break
            }
            switch entry {
            case .clear:
                header.pointee.parameters = 0
                header.pointee.intermediate_count = 0
                entry = .none
            case .dcsHook:
                if !finishHeader(final: byte, csi: false, typed: false) { entry = .none }
            default: break
            }
            state = step.state
            if action != .none && action != .ignore || step.exit != .none || entry != .none || state == .ground || index == count {
                // The handler consumes exit, body and entry in that order.
                token.pointee.transition = UInt16(state.rawValue) | UInt16(action.rawValue) << 4
                    | UInt16(step.exit.rawValue) << 8 | UInt16(entry.rawValue) << 10
                token.pointee.start = start
                break
            }
        }
        header.pointee.state = state.rawValue
        return index
    }

    // Deliver a normal OSC/APC payload together with its opening and closing
    // effects. A split read leaves the string open. Cancelling controls fall
    // through the regular chart so their ordered actions stay observable.
    private func readString(_ bytes: UnsafePointer<UInt8>, count: Int, from incoming: Chart.State) -> Int {
        var state = incoming
        var start = 0
        if incoming == .ground || incoming == .escape {
            let prefix = incoming == .ground ? 1 : 0
            guard count > prefix, prefix == 0 || bytes[0] == 0x1b else { return 0 }
            switch bytes[prefix] {
            case 0x5d: state = .oscString
            case 0x5f, 0x5e, 0x58: state = .sosPmApcString
            default: return 0
            }
            start = prefix + 1
        } else if incoming != .oscString && incoming != .sosPmApcString { return 0 }
        let osc = state == .oscString
        let length = Self.payloadLength(bytes + start, count: count - start, action: osc ? .oscPut : .apcPut)
        let end = start + length
        var suffix = 0
        if end < count {
            let terminator = bytes[end]
            if terminator == 0x1b {
                suffix = 1
                state = .escape
                if end + 1 < count && bytes[end + 1] == 0x5c {
                    suffix += 1
                    state = .ground
                }
            } else if terminator == (osc ? 0x07 : 0x9c) {
                suffix = 1
                state = .ground
            }
        }
        guard end + suffix > 0 else { return 0 }
        if incoming == .ground || suffix > 0 && bytes[end] == 0x1b {
            header.pointee.parameters = 0
            header.pointee.intermediate_count = 0
        }
        header.pointee.state = state.rawValue
        token.pointee.string_start = start != 0
        token.pointee.string_kind = osc ? 1 : 2
        token.pointee.start = start
        token.pointee.terminator_length = UInt8(suffix)
        return end + suffix
    }

    private func finishHeader(final: UInt8, csi: Bool, typed: Bool) -> Bool {
        var parameters = VTParameters(word: header.pointee.parameters)
        return finish(&parameters, final: final, csi: csi, typed: typed)
    }

    @inline(__always)
    private func finish(_ parameters: inout VTParameters, final: UInt8, csi: Bool, typed: Bool) -> Bool {
        let valid = parameters.finish(into: slots)
        header.pointee.parameters = parameters.word | (valid ? 0 : 1 << 49)
        guard valid else { return false }
        if csi && final != 0x6d && parameters.colons != 0 {
            token.pointee.control_effect = ControlEffect.invalidSeparator.rawValue
            return false
        }
        if typed {
            let used = Int(header.pointee.intermediate_count)
            if final == 0x6d && used == 0 {
                token.pointee.rendition_count = UInt8(parseGraphicRendition(slots, parameters.count, parameters.colons, rendition))
                token.pointee.command = VTCSICommand(.graphicRendition).encoded
                return true
            }
            token.pointee.command = VTCSICommand.decode(
                final: final, prefix: .init(.init(start: intermediates, count: used)), parameters: .init(start: slots, count: parameters.count)
            ).encoded
        }
        return true
    }

    // At least the first byte belongs to the payload. C1 bytes are data
    // inside OSC and DCS. APC treats them as control boundaries.
    private static func payloadLength(_ bytes: UnsafePointer<UInt8>, count: Int, action: Chart.Action) -> Int {
        var index = 0
        let ones: UInt64 = 0x0101010101010101
        let high: UInt64 = 0x8080808080808080
        // A borrow may mark another lane after a real match. Scan that
        // final word bytewise to resolve the exact end of the payload.
        func matches(_ word: UInt64, _ byte: UInt64) -> UInt64 {
            let x = word ^ (byte * ones)
            return (x &- ones) & ~x & high
        }
        while index + 8 <= count {
            let word = UnsafeRawPointer(bytes + index).loadUnaligned(as: UInt64.self)
            let stop: UInt64
            if action == .oscPut {
                stop = (word &- 0x2020202020202020) & ~word & high
            } else {
                let cancel = matches(word, 0x18) | matches(word & ~ones, 0x1a)
                stop = cancel | (action == .apcPut ? word & high : matches(word, 0x7f))
            }
            if stop != 0 { break }
            index += 8
        }
        while index < count {
            let byte = bytes[index]
            switch action {
            case .oscPut: if byte < 0x20 { return index }
            case .apcPut: if byte == 0x18 || byte == 0x1a || byte == 0x1b || byte >= 0x80 { return index }
            default: if byte == 0x18 || byte == 0x1a || byte == 0x1b || byte == 0x7f { return index }
            }
            index += 1
        }
        return index
    }
}
