nonisolated enum ScreenAllocationProbe {
    static func grid(_ stage: UInt8) -> Bool {
        true
    }

    static func page(pooled: Bool) -> Bool {
        true
    }
}
