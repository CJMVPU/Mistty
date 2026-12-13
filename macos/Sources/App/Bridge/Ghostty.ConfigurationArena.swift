import Darwin

/// Typed keybindings and option strings borrow their bytes from the generation.
/// One writer builds the generation, then all readers see immutable storage.
nonisolated final class ConfigurationArena {
    private var block: UnsafeMutableRawPointer?
    private var used = 0
    private var capacity = 0
    private var nextCapacity = 4096
    private var last: UnsafeMutableRawPointer?

    func allocate(_ length: Int, alignment: Int) -> UnsafeMutableRawPointer? {
        guard length >= 0, alignment > 0, alignment.nonzeroBitCount == 1 else { return nil }
        if let pointer = take(length, alignment: alignment) { return pointer }
        let header = MemoryLayout<UnsafeMutableRawPointer?>.stride
        guard length <= Int.max - header - (alignment - 1) else { return nil }
        let size = max(nextCapacity, header + alignment - 1 + length)
        guard let new = malloc(size) else { return nil }
        new.storeBytes(of: block, as: UnsafeMutableRawPointer?.self)
        block = new
        used = header
        capacity = size
        nextCapacity = min(65536, nextCapacity * 2)
        return take(length, alignment: alignment)
    }

    private func take(_ length: Int, alignment: Int) -> UnsafeMutableRawPointer? {
        guard let block else { return nil }
        let address = UInt(bitPattern: block + used)
        let padding = Int((0 &- address) & UInt(alignment - 1))
        guard padding <= capacity - used, length <= capacity - used - padding else { return nil }
        let result = block + used + padding
        used += padding + length
        last = result
        return result
    }

    func resize(_ address: UnsafeMutableRawPointer, from old: Int, to new: Int) -> Bool {
        guard address == last, let block, block + used == address + old else { return new <= old }
        guard new <= capacity - (used - old) else { return false }
        used += new - old
        return true
    }

    deinit {
        while let current = block {
            block = current.load(as: UnsafeMutableRawPointer?.self)
            free(current)
        }
    }
}

nonisolated func allocateConfigurationBytes(_ raw: UnsafeMutableRawPointer, _ length: Int, _ alignment: Int) -> UnsafeMutableRawPointer? {
    Unmanaged<ConfigurationArena>.fromOpaque(raw).takeUnretainedValue().allocate(length, alignment: alignment)
}
