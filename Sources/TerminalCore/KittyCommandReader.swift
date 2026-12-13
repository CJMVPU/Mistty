/// One APC owns a field table and a bounded encoded payload across all its reads.
/// A field is present only after its complete value has been accepted.
nonisolated struct KittyCommandReader {
    let state: UnsafeMutablePointer<APCStorage>

    private enum Stage: UInt8 { case key, ignoredKey, value, ignoredValue, payload }

    func begin(limit: Int) {
        state.pointee.limit = limit
        state.pointee.kitty.fields.present = 0
        state.pointee.kitty.stage = Stage.key.rawValue
        state.pointee.kitty.token_count = 0
    }

    private var token: UnsafeMutablePointer<UInt8> {
        let offset = MemoryLayout<KittyStorage>.offset(of: \.token)!
        return (UnsafeMutableRawPointer(kitty) + offset).assumingMemoryBound(to: UInt8.self)
    }

    private var kitty: UnsafeMutablePointer<KittyStorage> {
        let offset = MemoryLayout<APCStorage>.offset(of: \.kitty)!
        return (UnsafeMutableRawPointer(state) + offset).assumingMemoryBound(to: KittyStorage.self)
    }

    private var values: UnsafeMutablePointer<UInt32> {
        let table = MemoryLayout<KittyStorage>.offset(of: \.fields)!
        let offset = MemoryLayout<KittyFields>.offset(of: \.values)!
        return (UnsafeMutableRawPointer(kitty) + table + offset).assumingMemoryBound(to: UInt32.self)
    }

    private static func slot(_ key: UInt8) -> Int? {
        switch key {
        case UInt8(ascii: "a")...UInt8(ascii: "z"): Int(key - UInt8(ascii: "a"))
        case UInt8(ascii: "A")...UInt8(ascii: "Z"): 26 + Int(key - UInt8(ascii: "A"))
        default: nil
        }
    }

    func field(_ key: UInt8) -> UInt32? {
        guard let index = Self.slot(key), kitty.pointee.fields.present & (UInt64(1) << index) != 0 else { return nil }
        return values[index]
    }

    private func store(_ value: UInt32) {
        guard let index = Self.slot(kitty.pointee.key) else { return }
        values[index] = value
        kitty.pointee.fields.present |= UInt64(1) << index
    }

    private func finishValue(_ length: Int) -> UInt8 {
        guard length > 0 else { return KittyResult.invalidCharacter }
        let text = token, first = text[0]
        if length == 1 {
            let digit = first &- UInt8(ascii: "0")
            store(UInt32(digit < 10 ? digit : first))
            return KittyResult.ok
        }
        let negative = first == UInt8(ascii: "-")
        let start = negative || first == UInt8(ascii: "+") ? 1 : 0
        guard text[start] != UInt8(ascii: "_"), text[length - 1] != UInt8(ascii: "_") else { return KittyResult.invalidCharacter }
        let key = kitty.pointee.key
        let signed = key == UInt8(ascii: "z") || key == UInt8(ascii: "H") || key == UInt8(ascii: "V")
        let limit: UInt64 = if signed { UInt64(Int32.max) + (negative ? 1 : 0) } else { negative ? 0 : UInt64(UInt32.max) }
        var magnitude: UInt64 = 0
        for index in start..<length {
            let byte = text[index]
            if byte == UInt8(ascii: "_") { continue }
            let digit = byte &- UInt8(ascii: "0")
            guard digit < 10 else { return KittyResult.invalidCharacter }
            magnitude = magnitude * 10 + UInt64(digit)
            guard magnitude <= limit else { return KittyResult.overflow }
        }
        let value = UInt32(magnitude)
        store(negative ? 0 &- value : value)
        return KittyResult.ok
    }

    func read(_ bytes: UnsafeBufferPointer<UInt8>, allocator: UnsafeMutableRawPointer, resize: APCResize) -> UInt8 {
        guard !bytes.isEmpty else { return KittyResult.ok }
        var stage = Stage(rawValue: kitty.pointee.stage)!
        var length = Int(kitty.pointee.token_count)
        var index = 0
        defer {
            kitty.pointee.stage = stage.rawValue
            kitty.pointee.token_count = UInt8(length)
        }
        while index < bytes.count {
            if stage == .payload {
                let used = state.pointee.count, appended = bytes.count - index
                guard appended <= state.pointee.limit - used else { return KittyResult.outOfMemory }
                let needed = used + appended
                if needed > state.pointee.capacity && !resize(allocator, state, needed) { return KittyResult.outOfMemory }
                (state.pointee.bytes + used).update(from: bytes.baseAddress! + index, count: appended)
                state.pointee.count = needed
                return KittyResult.ok
            }
            let byte = bytes[index]
            index += 1
            switch stage {
            case .key where byte == UInt8(ascii: "="):
                if length == 1 {
                    kitty.pointee.key = token[0]
                    stage = .value
                } else { stage = .ignoredValue }
                length = 0
            case .key where byte == UInt8(ascii: ";"): stage = .payload
            case .value where byte == UInt8(ascii: ",") || byte == UInt8(ascii: ";"):
                stage = byte == UInt8(ascii: ",") ? .key : .payload
                let result = finishValue(length)
                guard result == KittyResult.ok else { return result }
                length = 0
            case .key, .value:
                if length == MemoryLayout.size(ofValue: KittyStorage().token) {
                    stage = stage == .key ? .ignoredKey : .ignoredValue
                    length = 0
                } else {
                    token[length] = byte
                    length += 1
                }
            case .ignoredKey where byte == UInt8(ascii: "="): stage = .ignoredValue
            case .ignoredValue where byte == UInt8(ascii: ","): stage = .ignoredKey
            case .ignoredValue where byte == UInt8(ascii: ";"): stage = .payload
            default: break
            }
        }
        return KittyResult.ok
    }

    func finishFields(into output: UnsafeMutablePointer<KittyParameters>) -> UInt8 {
        switch Stage(rawValue: kitty.pointee.stage)! {
        case .key, .ignoredKey: return KittyResult.invalidFormat
        case .value:
            kitty.pointee.stage = Stage.payload.rawValue
            let result = finishValue(Int(kitty.pointee.token_count))
            guard result == KittyResult.ok else { return result }
            kitty.pointee.token_count = 0
        case .ignoredValue, .payload: break
        }
        let action = field(UInt8(ascii: "a")) ?? UInt32(UInt8(ascii: "t"))
        guard let byte = UInt8(exactly: action) else { return KittyResult.invalidFormat }
        kitty.pointee.action = byte
        kitty.pointee.quiet = UInt8(min(field(UInt8(ascii: "q")) ?? 0, 2))
        return parameters(action: byte, into: output)
    }

    func takePayload(allocator: UnsafeMutableRawPointer, resize: APCResize, decode: KittyDecode, output: UnsafeMutablePointer<KittyPayload>) -> UInt8 {
        let length = decode(state.pointee.bytes, state.pointee.count)
        guard length >= 0 else { return KittyResult.invalidData }
        state.pointee.count = length
        guard resize(allocator, state, length) else { return KittyResult.outOfMemory }
        output.pointee = .init(bytes: state.pointee.bytes, count: length)
        state.pointee.bytes = nil
        state.pointee.count = 0
        state.pointee.capacity = 0
        return KittyResult.ok
    }
}
