import GhosttyKit

typealias ScreenGridLifetime = ghostty_grid_lifetime_s
typealias ScreenGridOptions = ghostty_grid_options_s

nonisolated enum ScreenAllocationProbe {
    static func grid(_ stage: UInt8) -> Bool {
        true
    }

    static func page(pooled: Bool) -> Bool {
        true
    }
}
typealias ScreenGridStorage = ghostty_grid_storage_s
