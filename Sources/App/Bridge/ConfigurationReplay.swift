import OSLog

/// Ordered configuration operations. Clones share the two arrays until either
/// generation changes. Each entry refers to bytes by offset, so include ordering
/// can change without moving or reparsing the original bytes.
private nonisolated final class ConfigurationReplay {
    struct Appearances: OptionSet {
        let rawValue: UInt8
        static let light = Self(rawValue: 1)
        static let dark = Self(rawValue: 2)
        static let both: Self = [.light, .dark]
    }

    struct Entry {
        let offset, length: Int
        let kind: ReplayKind
        var appearances: Appearances
    }
    var entries: [Entry] = []
    var bytes: [UInt8] = []

    init(copying other: ConfigurationReplay? = nil) {
        if let other {
            entries = other.entries
            bytes = other.bytes
        }
    }

    func append(_ kind: ReplayKind, appearances: Appearances = .both, payload: UnsafeBufferPointer<UInt8>) {
        entries.append(Entry(offset: bytes.count, length: payload.count, kind: kind, appearances: appearances))
        bytes.append(contentsOf: payload)
    }

    func sealTheme(dark: Bool, palette: UnsafeBufferPointer<UInt8>) {
        let appearance: Appearances = dark ? .dark : .light
        append(ReplayKind.palette, appearances: appearance, payload: palette)
        for index in entries.indices {
            if entries[index].kind == ReplayKind.command { break }
            if entries[index].kind == ReplayKind.argument { entries[index].appearances.formIntersection(appearance) }
        }
    }

    func finishIncludes(start: Int) {
        guard start < entries.count,
              let command = entries[..<start].firstIndex(where: { $0.kind == ReplayKind.command }) else { return }
        let includes = Array(entries[start...])
        entries.removeSubrange(start...)
        entries.insert(contentsOf: includes, at: command)
    }

    static func from(_ address: UnsafeMutableRawPointer) -> ConfigurationReplay {
        Unmanaged<ConfigurationReplay>.fromOpaque(address).takeUnretainedValue()
    }
}

nonisolated func releaseConfigurationReplay(_ address: UnsafeMutableRawPointer) {
    Unmanaged<ConfigurationReplay>.fromOpaque(address).release()
}

nonisolated func countConfigurationReplay(_ address: UnsafeMutableRawPointer) -> Int {
    ConfigurationReplay.from(address).entries.count
}

nonisolated func appendConfigurationReplay(_ address: UnsafeMutableRawPointer?, _ kind: ReplayKind,
                                           _ bytes: UnsafePointer<UInt8>?, _ length: Int) -> UnsafeMutableRawPointer {
    let owner = address.map(ConfigurationReplay.from) ?? ConfigurationReplay()
    owner.append(kind, payload: .init(start: bytes, count: length))
    return address ?? Unmanaged.passRetained(owner).toOpaque()
}

nonisolated func sealConfigurationTheme(_ address: UnsafeMutableRawPointer?, _ dark: Bool,
                                        _ palette: UnsafePointer<UInt8>, _ count: Int) -> UnsafeMutableRawPointer {
    let owner = address.map(ConfigurationReplay.from) ?? ConfigurationReplay()
    owner.sealTheme(dark: dark, palette: .init(start: palette, count: count))
    return address ?? Unmanaged.passRetained(owner).toOpaque()
}

nonisolated func finishConfigurationIncludes(_ address: UnsafeMutableRawPointer, _ start: Int) {
    ConfigurationReplay.from(address).finishIncludes(start: start)
}

/// The schema parser pulls arguments synchronously. Apply intervening side effects before
/// yielding its next argument, including effects encountered while it consumes the -e tail.
private nonisolated struct ReplayCursor {
    var entries: ArraySlice<ConfigurationReplay.Entry>
    let bytes: UnsafeBufferPointer<UInt8>
    let appearance: ConfigurationReplay.Appearances
    let config: UnsafeMutableRawPointer
    let target: OptionJournals

    mutating func next() -> UnsafeBufferPointer<UInt8>? {
        while let entry = entries.popFirst() {
            // Empty command arguments are valid. Only a nil pointer signals end of input.
            let pointer = bytes.baseAddress.map { $0 + entry.offset } ?? ("" as StaticString).utf8Start
            let payload = UnsafeBufferPointer(start: pointer, count: entry.length)
            let matches = entry.appearances.contains(appearance)
            switch entry.kind {
            case ReplayKind.command:
                return .init(start: ("-e" as StaticString).utf8Start, count: 2)
            case ReplayKind.argument:
                if matches { return payload }
            case ReplayKind.directory:
                do { try ConfigurationStorage.expandPaths(in: config, base: payload) } catch {
                    Logger(subsystem: "com.cjmvpu.mistty", category: "config").warning("Error expanding paths: \(String(describing: error), privacy: .public)")
                }
            case ReplayKind.warning:
                if ConfigurationStorage.appendWarning(config, pointer, entry.length) { preserve(entry, payload) }
            case ReplayKind.palette:
                precondition(target.palette_len == payload.count)
                if matches { target.palette.update(from: pointer, count: payload.count) }
                // Keep the opposite appearance's palette for the next theme change.
                preserve(entry, payload)
            default: preconditionFailure("Invalid configuration replay operation")
            }
        }
        return nil
    }

    private func preserve(_ entry: ConfigurationReplay.Entry, _ payload: UnsafeBufferPointer<UInt8>) {
        let slot = target.replay!
        let owner = slot.pointee.map(ConfigurationReplay.from) ?? ConfigurationReplay()
        owner.append(entry.kind, appearances: entry.appearances, payload: payload)
        if slot.pointee == nil { slot.pointee = Unmanaged.passRetained(owner).toOpaque() }
    }
}

/// The source journal keeps all yielded byte spans alive until the consumer returns.
nonisolated func withReplayArguments(_ address: UnsafeMutableRawPointer, from start: Int, dark: Bool,
                                     config: UnsafeMutableRawPointer, consume: (() -> UnsafeBufferPointer<UInt8>?) throws -> Void) rethrows {
    let journal = ConfigurationReplay.from(address)
    guard start < journal.entries.count else { return }
    try journal.bytes.withUnsafeBufferPointer { bytes in
        var cursor = ReplayCursor(entries: journal.entries[start...], bytes: bytes, appearance: dark ? .dark : .light,
                                  config: config, target: ConfigurationStorage.journals(config))
        try consume { cursor.next() }
    }
}

nonisolated func parseConfigurationInput(_ bytes: UnsafeBufferPointer<UInt8>, fd: Int32, path: UnsafeBufferPointer<UInt8>,
                                         sources: UnsafeMutablePointer<UnsafeMutableRawPointer?>?,
                                         replay: UnsafeMutablePointer<UnsafeMutableRawPointer?>,
                                         assign: (UnsafeBufferPointer<UInt8>, UnsafePointer<UInt8>?, Int, Int) -> Bool) -> ConfigurationText.Result {
    if let sources {
        let owner = sources.pointee.map { Unmanaged<ConfigurationSources>.fromOpaque($0).takeUnretainedValue() } ?? ConfigurationSources()
        owner.append(path: path, bytes: bytes)
        if sources.pointee == nil { sources.pointee = Unmanaged.passRetained(owner).toOpaque() }
    }

    var journal = replay.pointee.map(ConfigurationReplay.from)
    return ConfigurationText.parse(bytes: bytes, fd: fd) { argument, line, equal in
        let start = argument.baseAddress!
        let end = equal ?? argument.count
        let key = UnsafeBufferPointer(start: start + 2, count: end - 2)
        // Normalize before recording. A theme or appearance change reapplies
        // journal entries as arguments, without going through the file parser.
        if key.elementsEqual(SettingsUpgrade.retired.utf8) { return true }
        func apply(_ argument: UnsafeBufferPointer<UInt8>) -> Bool {
            if sources != nil || !key.elementsEqual("palette".utf8) {
                if journal == nil {
                    let owner = ConfigurationReplay()
                    replay.pointee = Unmanaged.passRetained(owner).toOpaque()
                    journal = owner
                }
                journal!.append(ReplayKind.argument, payload: argument)
            }
            let value = equal.map { argument.baseAddress! + $0 + 1 }
            return assign(key, value, equal.map { argument.count - $0 - 1 } ?? 0, line)
        }
        if let equal {
            for (name, old, new) in SettingsUpgrade.replacements
            where key.elementsEqual(name.utf8) && argument[(equal + 1)...].elementsEqual(old.utf8) {
                let upgraded = Array(argument[...equal]) + new.utf8
                return upgraded.withUnsafeBufferPointer(apply)
            }
        }
        return apply(argument)
    }
}
