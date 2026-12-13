import PlatformSupport

nonisolated enum KittyImageLimits {
    static let byteLimit = Int(TerminalLimits.kittyImageLimit)
    static let dimensionLimit = UInt32(TerminalLimits.kittyImageDimension)
}

nonisolated func openKittySharedMemory(_ name: UnsafePointer<CChar>) -> Int32 {
    mistty_shm_open_read(name)
}
