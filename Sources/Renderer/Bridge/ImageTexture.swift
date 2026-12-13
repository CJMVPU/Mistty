#if !MISTTY_REPLAY
import Metal

nonisolated enum RenderImageStatus { case keep, remove, noMemory, uploadFailed }
#endif

nonisolated public struct RenderImageRecord {
    var pending: RenderImagePixels = .init()
    #if !MISTTY_REPLAY
    var texture: (any MTLTexture)?
    #endif
    var texel_bytes: Int = 0
    var allocated_bytes: Int = 0
    var unloading: Bool = false
    var capture_selected: Bool = false
}

nonisolated public struct RenderImageEntry {
    var image: RenderImageRecord = .init()
    var generation: UInt64 = 0
}

nonisolated public struct RenderImageSlots {
    var occupied: UnsafeMutablePointer<UInt8>! = nil
    var keys: UnsafeMutablePointer<UInt32>! = nil
    var entries: UnsafeMutablePointer<RenderImageEntry>! = nil
    var capacity: Int = 0
    var count: Int = 0
    var removed: Int = 0
}
