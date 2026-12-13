import Foundation

nonisolated extension SettingsLayer: Encodable where Text == String {
    var source: URL { URL(fileURLWithPath: path) }

    init(text: String, source: URL) { self.init(text: text, path: source.path) }

    private enum CodingKeys: String, CodingKey { case text, source }
    func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(text, forKey: .text)
        try fields.encode(path, forKey: .source)
    }
}

nonisolated extension SettingsInput: Encodable where Text == String {
    private enum CodingKeys: String, CodingKey { case layers, values }
    func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(layers, forKey: .layers)
        try fields.encode(values, forKey: .values)
    }
}

nonisolated extension SettingsRecord: Encodable where Input == SettingsInput<String>, Revision == UUID {
    private enum CodingKeys: String, CodingKey { case schema, revision, current, previous }
    func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(schema, forKey: .schema)
        try fields.encode(revision, forKey: .revision)
        try fields.encode(current, forKey: .current)
        try fields.encodeIfPresent(previous, forKey: .previous)
    }

    init(current: Input, previous: Input? = nil) { self.init(revision: UUID(), current: current, previous: previous) }
}

nonisolated extension SettingsRecord where Input == SettingsInput<String>, Revision == UUID {
    static func decode(_ data: Data) throws -> Self {
        let raw = try data.withUnsafeBytes {
            try SettingsDocumentReader(json: SettingsJSON($0.bindMemory(to: UInt8.self))).decode()
        }
        func text(_ bytes: [UInt8]) throws -> String {
            guard let string = String(validating: bytes, as: UTF8.self) else { throw SettingsDecodeError.syntax }
            return string
        }
        func input(_ bytes: SettingsInput<[UInt8]>) throws -> Input {
            let layers = try bytes.layers.map { try SettingsLayer(text: text($0.text), path: text($0.path)) }
            var values: [String: String] = [:]
            for (key, value) in bytes.values {
                // The editor cannot round-trip byte-distinct, canonically equivalent keys.
                guard try values.updateValue(text(value), forKey: text(key)) == nil else { throw SettingsDecodeError.duplicateField }
            }
            return Input(layers: layers, values: values)
        }
        return try Self(revision: raw.revision, current: input(raw.current), previous: raw.previous.map(input))
    }
}
