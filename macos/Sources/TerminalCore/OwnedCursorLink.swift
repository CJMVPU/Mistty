// The cursor owns the URI and optional explicit ID across page replacements.
nonisolated struct OwnedCursorLink {
    private let key: PageHyperlinkInput
    private let memory: ScreenMemory

    static func view(_ handle: UnsafeRawPointer) -> PageHyperlinkInput {
        handle.assumingMemoryBound(to: Self.self).pointee.key
    }

    static func copy(_ source: PageHyperlinkInput, memory: ScreenMemory) -> UnsafeMutableRawPointer? {
        let size = MemoryLayout<Self>.stride
        guard let handle = memory.allocate(size) else { return nil }
        func duplicate(_ bytes: UnsafePointer<UInt8>, count: Int) -> UnsafePointer<UInt8>? {
            // An empty explicit ID has a present pointer and owns zero bytes.
            if count == 0 { return UnsafeRawPointer(handle).assumingMemoryBound(to: UInt8.self) }
            guard let copy = memory.allocate(count) else { return nil }
            copy.copyMemory(from: bytes, byteCount: count)
            return UnsafeRawPointer(copy).assumingMemoryBound(to: UInt8.self)
        }

        var key = source
        guard let uri = duplicate(source.uri, count: source.uri_length) else {
            memory.release(handle, size)
            return nil
        }
        key.uri = uri
        if let explicit = source.explicit_id {
            guard let id = duplicate(explicit, count: source.id_length) else {
                if source.uri_length > 0 { memory.release(UnsafeMutableRawPointer(mutating: uri), source.uri_length) }
                memory.release(handle, size)
                return nil
            }
            key.explicit_id = id
        }
        handle.bindMemory(to: Self.self, capacity: 1).initialize(to: .init(key: key, memory: memory))
        return handle
    }

    static func destroy(_ handle: UnsafeMutableRawPointer) {
        let owner = handle.assumingMemoryBound(to: Self.self).move()
        let key = owner.key
        if let id = key.explicit_id, key.id_length != 0 { owner.memory.release(UnsafeMutableRawPointer(mutating: id), key.id_length) }
        if key.uri_length != 0 { owner.memory.release(UnsafeMutableRawPointer(mutating: key.uri), key.uri_length) }
        owner.memory.release(handle, MemoryLayout<Self>.stride)
    }
}
