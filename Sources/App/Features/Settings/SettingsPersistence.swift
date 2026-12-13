import Foundation

nonisolated extension SettingsLayer: Codable where Text == String {
    var source: URL { URL(fileURLWithPath: path) }

    init(text: String, source: URL) { self.init(text: text, path: source.path) }

    private enum CodingKeys: String, CodingKey { case text, source }
    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        self.init(text: try fields.decode(String.self, forKey: .text),
                  source: URL(fileURLWithPath: try fields.decode(String.self, forKey: .source)))
    }

    func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(text, forKey: .text)
        try fields.encode(path, forKey: .source)
    }
}

nonisolated extension SettingsInput: Codable where Text == String {
    private enum CodingKeys: String, CodingKey { case layers, values }
    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        self.init(layers: try fields.decode([SettingsLayer<String>].self, forKey: .layers),
                  values: try fields.decode([String: String].self, forKey: .values))
        SettingsUpgrade.apply(&values) { $0 }
    }

    func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(layers, forKey: .layers)
        try fields.encode(values, forKey: .values)
    }
}

nonisolated extension SettingsRecord: Codable where Input == SettingsInput<String>, Revision == UUID {
    private enum CodingKeys: String, CodingKey { case schema, revision, current, previous }
    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        self.init(schema: try fields.decode(Int.self, forKey: .schema), revision: try fields.decode(UUID.self, forKey: .revision),
                  current: try fields.decode(Input.self, forKey: .current), previous: try fields.decodeIfPresent(Input.self, forKey: .previous))
    }

    func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(schema, forKey: .schema)
        try fields.encode(revision, forKey: .revision)
        try fields.encode(current, forKey: .current)
        try fields.encodeIfPresent(previous, forKey: .previous)
    }

    init(current: Input, previous: Input? = nil) { self.init(revision: UUID(), current: current, previous: previous) }
}
