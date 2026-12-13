/// An APC starts with a protocol identifier. Unknown content can be retained
/// up to the limit captured when its identifier arrived.
nonisolated struct ApplicationProgramCommand {
    let state: UnsafeMutablePointer<APCStorage>
    let allocator: UnsafeMutableRawPointer
    let resize: APCResize

    func read(_ input: UnsafeBufferPointer<UInt8>, kittyEnabled: Bool, kittyLimit: Int, unknownLimit: Int) -> UInt8 {
        precondition(!input.isEmpty)
        switch state.pointee.phase {
        case APCPhase.identify:
            if input[0] == UInt8(ascii: "G") {
                state.pointee.phase = kittyEnabled ? APCPhase.kitty : APCPhase.ignore
                guard kittyEnabled else { return KittyResult.ok }
                let command = KittyCommandReader(state: state)
                command.begin(limit: kittyLimit)
                return command.read(.init(rebasing: input.dropFirst()), allocator: allocator, resize: resize)
            }
            guard unknownLimit > 0 else {
                state.pointee.phase = APCPhase.ignore
                return KittyResult.ok
            }
            state.pointee.phase = APCPhase.unknown
            state.pointee.limit = unknownLimit
            // Process the identifying byte first to preserve its capture even
            // if growing for the remainder fails.
            append(input.baseAddress!, count: 1)
            append(input.baseAddress! + 1, count: input.count - 1)
        case APCPhase.unknown:
            append(input.baseAddress!, count: input.count)
        case APCPhase.kitty:
            return KittyCommandReader(state: state).read(input, allocator: allocator, resize: resize)
        case APCPhase.ignore: break
        default: preconditionFailure("inactive APC")
        }
        return KittyResult.ok
    }

    private func append(_ bytes: UnsafePointer<UInt8>, count: Int) {
        guard count > 0 else { return }
        let used = state.pointee.count, limit = state.pointee.limit
        let retained = min(count, limit - used)
        if retained < count { state.pointee.truncated = true }
        guard retained > 0 else { return }
        let needed = used + retained, capacity = state.pointee.capacity
        if needed > capacity {
            let doubled = capacity > limit / 2 ? limit : capacity * 2
            guard resize(allocator, state, max(needed, doubled)) else {
                state.pointee.truncated = true
                return
            }
        }
        (state.pointee.bytes + used).update(from: bytes, count: retained)
        state.pointee.count = needed
    }

    /// On completion, transfer the unknown bytes after resizing the allocation
    /// to its exact length. Restart, failure and destruction discard partial input.
    func close(next: UInt8, output: UnsafeMutablePointer<APCUnknown>?) -> UInt8 {
        let previous = state.pointee.phase
        state.pointee.phase = next
        if previous == APCPhase.kitty {
            if state.pointee.bytes != nil { _ = resize(allocator, state, 0) }
            state.pointee.count = 0
            return previous
        }
        guard previous == APCPhase.unknown else { return previous }
        if let output {
            let count = state.pointee.count
            if resize(allocator, state, count) {
                output.pointee = .init(bytes: state.pointee.bytes, count: count, truncated: state.pointee.truncated)
                state.pointee.bytes = nil
            } else {
                output.pointee = .init(bytes: nil, count: 0, truncated: true)
            }
        }
        if state.pointee.bytes != nil { _ = resize(allocator, state, 0) }
        state.pointee.count = 0
        state.pointee.capacity = 0
        state.pointee.truncated = false
        return previous
    }
}
