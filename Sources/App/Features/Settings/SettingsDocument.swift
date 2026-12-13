/// The persisted layer/input layout is shared by the editor and the byte-exact configuration reader.
nonisolated struct SettingsLayer<Text: Hashable & Sendable>: Equatable, Sendable {
    var text: Text
    var path: Text
}

nonisolated struct SettingsInput<Text: Hashable & Sendable>: Equatable, Sendable {
    var layers: [SettingsLayer<Text>] = []
    var values: [Text: Text] = [:]
}

nonisolated struct SettingsRecord<Input: Sendable, Revision: Sendable>: Sendable {
    var schema = 1
    var revision: Revision
    var current: Input
    var previous: Input?
}

/// Upgrade stored options without rewriting user files during a read. The CLI
/// and the settings editor decode the same archive through separate readers.
nonisolated enum SettingsUpgrade {
    static let retired = "claude-compatibility"
    static let replacements = [
        ("term", "xterm-ghostty", "xterm-mistty"),
        ("term", "ghostty", "mistty"),
        ("window-theme", "ghostty", "mistty"),
        ("theme", "Ghostty Default Style Dark", "Mistty Default Dark"),
    ]

    static func apply<Text: Hashable>(_ values: inout [Text: Text], encode: (String) -> Text) {
        values.removeValue(forKey: encode(retired))
        for (key, old, new) in replacements where values[encode(key)] == encode(old) {
            values[encode(key)] = encode(new)
        }
    }
}

nonisolated enum SettingsGeneration: Int32, Sendable {
    case current, previous, defaults

    static func select(current: Bool, previous: Bool) -> Self {
        if current { return .current }
        return previous ? .previous : .defaults
    }
}

nonisolated final class SettingsPayload: Sendable {
    typealias Bytes = [UInt8]
    let input: SettingsInput<Bytes>
    let orderedKeys: [Bytes]

    init(_ input: SettingsInput<Bytes>) {
        self.input = input
        orderedKeys = input.values.keys.sorted { $0.lexicographicallyPrecedes($1) }
    }

    convenience init(_ input: SettingsInput<String>) {
        self.init(.init(layers: input.layers.map { .init(text: Array($0.text.utf8), path: Array($0.path.utf8)) },
                        values: Dictionary(uniqueKeysWithValues: input.values.map { (Array($0.key.utf8), Array($0.value.utf8)) })))
    }
}

nonisolated final class SettingsArchive {
    let record: SettingsRecord<SettingsPayload, Void>
    init(_ current: SettingsInput<[UInt8]>, previous: SettingsInput<[UInt8]>? = nil) {
        record = .init(revision: (), current: SettingsPayload(current), previous: previous.map(SettingsPayload.init))
    }
}

nonisolated struct SettingsDocumentReader {
    typealias Bytes = [UInt8]
    let json: SettingsJSON
    let record: Bool

    func decode() throws(SettingsDecodeError) -> SettingsArchive {
        if !record {
            let value = try input()
            try json.consume(.end)
            return SettingsArchive(value)
        }
        var schema: Int?
        var current: SettingsInput<Bytes>?
        var previous: SettingsInput<Bytes>?
        var sawPrevious = false
        try json.consume(.object)
        while try json.peek() != .objectEnd {
            switch try field() {
            case "schema":
                guard schema == nil else { throw .duplicateField }
                schema = Int(try json.integer())
            case "current":
                guard current == nil else { throw .duplicateField }
                current = try input()
            case "previous":
                guard !sawPrevious else { throw .duplicateField }
                sawPrevious = true
                if try json.peek() == .null { try json.consume(.null) } else { previous = try input() }
            default: try ignore()
            }
        }
        try json.consume(.objectEnd)
        try json.consume(.end)
        guard let current, let schema else { throw .missingField }
        guard schema == 1 else { throw .version }
        return SettingsArchive(current, previous: previous)
    }

    private func input() throws(SettingsDecodeError) -> SettingsInput<Bytes> {
        var layers: [SettingsLayer<Bytes>]?
        var values: [Bytes: Bytes]?
        try json.consume(.object)
        while try json.peek() != .objectEnd {
            switch try field() {
            case "layers":
                guard layers == nil else { throw .duplicateField }
                try json.consume(.array)
                var result: [SettingsLayer<Bytes>] = []
                while try json.peek() != .arrayEnd { result.append(try layer()) }
                try json.consume(.arrayEnd)
                layers = result
            case "values":
                guard values == nil else { throw .duplicateField }
                try json.consume(.object)
                var result: [Bytes: Bytes] = [:]
                while try json.peek() != .objectEnd {
                    let key = try json.bytes(key: true)
                    guard key.count <= 4 * 1024 * 1024 else { throw .valueTooLong }
                    guard result[key] == nil else { throw .duplicateField }
                    result[key] = try json.bytes()
                }
                try json.consume(.objectEnd)
                values = result
            default: try ignore()
            }
        }
        try json.consume(.objectEnd)
        var upgraded = values ?? [:]
        SettingsUpgrade.apply(&upgraded) { Array($0.utf8) }
        return .init(layers: layers ?? [], values: upgraded)
    }

    private func layer() throws(SettingsDecodeError) -> SettingsLayer<Bytes> {
        var text: Bytes?
        var path: Bytes?
        try json.consume(.object)
        while try json.peek() != .objectEnd {
            switch try field() {
            case "text":
                guard text == nil else { throw .duplicateField }
                text = try json.bytes()
            case "source":
                guard path == nil else { throw .duplicateField }
                path = try json.bytes()
            default: try ignore()
            }
        }
        try json.consume(.objectEnd)
        guard let text, let path else { throw .missingField }
        return .init(text: text, path: path)
    }

    private func ignore() throws(SettingsDecodeError) {
        guard record else { throw .unknownField }
        try json.skip()
    }

    private func field() throws(SettingsDecodeError) -> String {
        guard let key = String(validating: try json.bytes(key: true), as: UTF8.self) else { throw .syntax }
        return key
    }
}
