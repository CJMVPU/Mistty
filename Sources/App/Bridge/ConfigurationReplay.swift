import OSLog

nonisolated enum ReplayKind: Equatable {
    case argument, command, directory, warning
    case palette(ConfigurationPalette)
}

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
    private(set) var entries: [Entry] = []
    fileprivate(set) var bytes: [UInt8] = []

    func append(_ kind: ReplayKind, appearances: Appearances = .both, payload: UnsafeBufferPointer<UInt8>) {
        entries.append(Entry(offset: bytes.count, length: payload.count, kind: kind, appearances: appearances))
        bytes.append(contentsOf: payload)
    }

    func appendPalette(_ palette: ConfigurationPalette, appearances: Appearances) {
        entries.append(.init(offset: bytes.count, length: 0, kind: .palette(palette), appearances: appearances))
    }

    func sealTheme(dark: Bool, palette: ConfigurationPalette) {
        let appearance: Appearances = dark ? .dark : .light
        appendPalette(palette, appearances: appearance)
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
                                     config: OptionGeneration, consume: (() -> UnsafeBufferPointer<UInt8>?) -> Void) {
    guard start < journal.entries.count else { return }
    journal.bytes.withUnsafeBufferPointer { bytes in
        var cursor = ReplayCursor(entries: journal.entries[start...], bytes: bytes, appearance: dark ? .dark : .light, config: config)
        consume { cursor.next() }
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
            let matches = entry.appearances.contains(appearance)
            // Empty command arguments are valid. Only a nil pointer signals end of input.
            let pointer = bytes.baseAddress.map { $0 + entry.offset } ?? ("" as StaticString).utf8Start
            let payload = UnsafeBufferPointer(start: pointer, count: entry.length)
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
                config.diagnostics.append(.init(message: Array(payload)))
                preserve(entry, payload)
            case .palette(let palette):
                if matches { config.palette = palette }
                config.replay.appendPalette(palette, appearances: entry.appearances)
            }
        }
        return nil
    }

    private func preserve(_ entry: ConfigurationReplay.Entry, _ payload: UnsafeBufferPointer<UInt8>) {
        config.replay.append(entry.kind, appearances: entry.appearances, payload: payload)
    }
}
