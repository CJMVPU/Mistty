import GhosttyKit

typealias KittyImageBufferStorage = ghostty_kitty_image_buffer_s

nonisolated enum KittyImageLimits {
    static let byteLimit = Int(GHOSTTY_KITTY_IMAGE_LIMIT)
    static let dimensionLimit = UInt32(GHOSTTY_KITTY_IMAGE_DIMENSION)
}

typealias KittyInputPolicy = ghostty_kitty_input_policy_s

nonisolated func openKittySharedMemory(_ name: UnsafePointer<CChar>) -> Int32 {
    cghostty_shm_open_read(name)
}
