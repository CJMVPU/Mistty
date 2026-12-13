// DEC VT parser state chart, with colon-form SGR and UTF-8 string payloads.
// The native input decoder shares the same transition chart across streams.
nonisolated enum VTStateMachine {
    enum State: UInt8, CaseIterable {
        case ground, escape, escapeIntermediate, csiEntry, csiIntermediate, csiParam, csiIgnore
        case dcsEntry, dcsParam, dcsIntermediate, dcsPassthrough, dcsIgnore, oscString, sosPmApcString
    }

    enum Action: UInt8, CaseIterable {
        case none, ignore, print, execute, collect, param, escDispatch, csiDispatch, put, oscPut, apcPut
    }

    enum Exit: UInt8, CaseIterable {
        case none, oscDispatch, dcsUnhook, apcEnd
    }

    enum Entry: UInt8, CaseIterable {
        case none, clear, oscStart, dcsHook, apcStart
    }

    struct Transition {
        let state: State
        let action: Action
        let exit: Exit
        let entry: Entry
    }

    static func transition(from source: State, byte: UInt8) -> Transition {
        let (destination, action) = next(from: source, byte: byte)
        guard source != destination else {
            return Transition(state: source, action: action, exit: .none, entry: .none)
        }
        let exit: Exit = switch source {
        case .oscString: .oscDispatch
        case .dcsPassthrough: .dcsUnhook
        case .sosPmApcString: .apcEnd
        default: .none
        }
        let entry: Entry = switch destination {
        case .escape, .csiEntry, .dcsEntry: .clear
        case .oscString: .oscStart
        case .dcsPassthrough: .dcsHook
        case .sosPmApcString: .apcStart
        default: .none
        }
        return Transition(state: destination, action: action, exit: exit, entry: entry)
    }

    private static func next(from state: State, byte: UInt8) -> (State, Action) {
        // A C1-range byte inside a UTF-8 DCS/OSC payload can be a continuation
        // byte, even 0x9C. Only the seven-bit ESC terminator ends such strings.
        if byte >= 0x80 {
            switch state {
            case .dcsPassthrough: return (state, .put)
            case .dcsIgnore: return (state, .ignore)
            case .oscString: return (state, .oscPut)
            default: break
            }
        }

        switch byte {
        case 0x18, 0x1A, 0x80...0x8F, 0x91...0x97, 0x99, 0x9A: return (.ground, .execute)
        case 0x1B: return (.escape, .none)
        case 0x90: return (.dcsEntry, .none)
        case 0x98, 0x9E, 0x9F: return (.sosPmApcString, .none)
        case 0x9B: return (.csiEntry, .none)
        case 0x9C: return (.ground, .none)
        case 0x9D: return (.oscString, .none)
        default: break
        }

        if byte < 0x20 {
            switch state {
            case .dcsPassthrough: return (state, .put)
            case .sosPmApcString: return (state, .apcPut)
            case .oscString where byte == 0x07: return (.ground, .none)
            case .oscString, .dcsEntry, .dcsParam, .dcsIntermediate, .dcsIgnore: return (state, .ignore)
            default: return (state, .execute)
            }
        }
        if byte >= 0x80 { return (state, .none) }

        // Except in a payload or ground state, DEL is ignored.
        if byte == 0x7F {
            switch state {
            case .ground, .sosPmApcString, .oscString, .dcsIgnore: break
            default: return (state, .ignore)
            }
        }
        switch state {
        case .ground: return (state, .print)
        case .sosPmApcString: return (state, .apcPut)
        case .oscString: return (state, .oscPut)
        case .dcsIgnore: return (state, .none)
        case .escape:
            switch byte {
            case 0x20...0x2F: return (.escapeIntermediate, .collect)
            case 0x50: return (.dcsEntry, .none)
            case 0x58, 0x5E, 0x5F: return (.sosPmApcString, .none)
            case 0x5B: return (.csiEntry, .none)
            case 0x5D: return (.oscString, .none)
            default: return (.ground, .escDispatch)
            }
        case .escapeIntermediate:
            return byte < 0x30 ? (state, .collect) : (.ground, .escDispatch)

        case .csiEntry, .csiParam, .csiIntermediate, .csiIgnore:
            if byte >= 0x40 { return (.ground, state == .csiIgnore ? .none : .csiDispatch) }
            if state == .csiIgnore { return (state, .ignore) }
            if byte < 0x30 { return (.csiIntermediate, .collect) }
            if state == .csiIntermediate || (state == .csiEntry && byte == 0x3A) { return (.csiIgnore, .none) }
            if byte <= 0x3B { return (.csiParam, .param) }
            return state == .csiEntry ? (.csiParam, .collect) : (.csiIgnore, .none)

        case .dcsEntry, .dcsParam, .dcsIntermediate:
            if byte >= 0x40 { return (.dcsPassthrough, .none) }
            if byte < 0x30 { return (.dcsIntermediate, .collect) }
            if state == .dcsIntermediate || byte == 0x3A { return (.dcsIgnore, .none) }
            if byte <= 0x3B { return (.dcsParam, .param) }
            return state == .dcsEntry ? (.dcsParam, .collect) : (.dcsIgnore, .none)
        case .dcsPassthrough: return (state, .put)
        }
    }
}
