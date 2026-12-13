import Foundation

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

// Older records can contain this key in either generation or in a captured
// text layer. Ignore it without rejecting the rest of the saved settings.
nonisolated enum RetiredSetting {
    static let cursorMode = "cursor-effect-mode"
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

nonisolated struct SettingsDocumentReader {
    typealias Bytes = [UInt8]
    typealias Record = SettingsRecord<SettingsInput<Bytes>, UUID>
    let json: SettingsJSON

    func decode() throws(SettingsDecodeError) -> Record {
        var revision: UUID?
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
            case "revision":
                guard revision == nil else { throw .duplicateField }
                try json.consume(.string)
                guard let text = String(validating: json.value, as: UTF8.self), let id = UUID(uuidString: text) else { throw .syntax }
                revision = id
            case "current":
                guard current == nil else { throw .duplicateField }
                current = try input()
            case "previous":
                guard !sawPrevious else { throw .duplicateField }
                sawPrevious = true
                if try json.peek() == .null { try json.consume(.null) } else { previous = try input() }
            default: try json.skip()
            }
        }
        try json.consume(.objectEnd)
        try json.consume(.end)
        guard let current, let schema, let revision else { throw .missingField }
        guard schema == 1 else { throw .version }
        return Record(revision: revision, current: current, previous: previous)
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
                result.removeValue(forKey: Array(RetiredSetting.cursorMode.utf8))
                values = result
            default: try json.skip()
            }
        }
        try json.consume(.objectEnd)
        guard let layers, let values else { throw .missingField }
        return .init(layers: layers, values: values)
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
            default: try json.skip()
            }
        }
        try json.consume(.objectEnd)
        guard let text, let path else { throw .missingField }
        return .init(text: text, path: path)
    }

    private func field() throws(SettingsDecodeError) -> String {
        guard let key = String(validating: try json.bytes(key: true), as: UTF8.self) else { throw .syntax }
        return key
    }
}
