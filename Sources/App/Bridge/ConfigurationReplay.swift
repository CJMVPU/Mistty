import OSLog

/// Byte offsets let include ordering change without moving the original bytes.
nonisolated final class ConfigurationReplay {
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

}

/// The source journal remains alive while its bytes are borrowed.
nonisolated func withReplayArguments(_ journal: ConfigurationReplay, from start: Int, dark: Bool,
                                     config: OptionGeneration, consume: (() -> UnsafeBufferPointer<UInt8>?) throws -> Void) rethrows {
    guard start < journal.entries.count else { return }
    try journal.bytes.withUnsafeBufferPointer { bytes in
        var cursor = ReplayCursor(entries: journal.entries[start...], bytes: bytes, appearance: dark ? .dark : .light, config: config)
        try consume { cursor.next() }
    }
}

/// The schema parser pulls arguments synchronously. Apply intervening side effects before
/// yielding its next argument, including effects encountered while it consumes the -e tail.
private nonisolated struct ReplayCursor {
    var entries: ArraySlice<ConfigurationReplay.Entry>
    let bytes: UnsafeBufferPointer<UInt8>
    let appearance: ConfigurationReplay.Appearances
    let config: OptionGeneration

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
                precondition(config.palette.count == payload.count)
                if matches { config.palette.baseAddress!.update(from: pointer, count: payload.count) }
                // Keep the opposite appearance's palette for the next theme change.
                preserve(entry, payload)
            default: preconditionFailure("Invalid configuration replay operation")
            }
        }
        return nil
    }

    private func preserve(_ entry: ConfigurationReplay.Entry, _ payload: UnsafeBufferPointer<UInt8>) {
        config.replay.append(entry.kind, appearances: entry.appearances, payload: payload)
    }
}

nonisolated func parseConfigurationInput(_ bytes: UnsafeBufferPointer<UInt8>, fd: Int32, path: UnsafeBufferPointer<UInt8>,
                                         config: OptionGeneration, recordSource: Bool,
                                         assign: (UnsafeBufferPointer<UInt8>, UnsafePointer<UInt8>?, Int, Int) -> Bool) -> ConfigurationText.Result {
    if recordSource {
        if config.sources == nil { config.sources = ConfigurationSources() }
        config.sources?.append(path: path, bytes: bytes)
    }
    return ConfigurationText.parse(bytes: bytes, fd: fd) { argument, line, equal in
        let start = argument.baseAddress!
        let end = equal ?? argument.count
        let key = UnsafeBufferPointer(start: start + 2, count: end - 2)
        if recordSource || !key.elementsEqual("palette".utf8) {
            config.replay.append(.argument, payload: argument)
        }
        let value = equal.map { start + $0 + 1 }
        return assign(key, value, equal.map { argument.count - $0 - 1 } ?? 0, line)
    }
}
