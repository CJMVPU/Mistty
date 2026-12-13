import Darwin

/// Image buffers are heap-owned independently of the screen page pools.
nonisolated struct KittyImageAllocator {
    func allocate(_ count: Int) -> UnsafeMutableRawPointer? {
        count > 0 ? malloc(count) : nil
    }

    func release(_ pointer: UnsafeMutableRawPointer?, _ count: Int) {
        if count > 0 { free(pointer) }
    }

    func pixels(_ count: Int) -> UnsafeMutablePointer<UInt8>? {
        // A non-null zero-length slice distinguishes an empty image from
        // a pending one. It must never be written to or freed.
        if count == 0 {
            let empty: StaticString = ""
            return .init(mutating: empty.utf8Start)
        }
        return allocate(count)?.assumingMemoryBound(to: UInt8.self)
    }

    func releasePixels(_ pointer: UnsafeMutablePointer<UInt8>?, _ count: Int) {
        release(pointer, count)
    }

    func makeAnimation() -> UnsafeMutablePointer<KittyAnimationRecord>? {
        guard let raw = allocate(MemoryLayout<KittyAnimationRecord>.stride) else { return nil }
        let result = raw.bindMemory(to: KittyAnimationRecord.self, capacity: 1)
        result.initialize(to: .init())
        return result
    }

    func destroyAnimation(_ animation: UnsafeMutablePointer<KittyAnimationRecord>) {
        animation.deinitialize(count: 1)
        release(animation, MemoryLayout<KittyAnimationRecord>.stride)
    }

    func resizeFrames(_ frames: UnsafeMutablePointer<KittyStoredFrame>?, requested: Int) -> UnsafeMutablePointer<KittyStoredFrame>? {
        let stride = MemoryLayout<KittyStoredFrame>.stride
        guard requested > 0, requested <= Int.max / stride else { return nil }
        guard let raw = realloc(frames, requested * stride) else { return nil }
        return raw.bindMemory(to: KittyStoredFrame.self, capacity: requested)
    }
}
