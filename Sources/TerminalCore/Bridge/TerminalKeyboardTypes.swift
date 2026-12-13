public nonisolated func mappedKeyModifiers(_ mappings: borrowing ConfigKeyRemaps, _ mods: UInt16) -> UInt16 {
    for index in 0..<mappings.count {
        let source = mappings.sources[index], keys = source & 0xf
        if mods & keys == keys, ((mods ^ source) >> 6) & keys == 0 {
            return mods & ~source | mappings.targets[index]
        }
    }
    return mods
}
