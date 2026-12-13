import Foundation

/// The ordered snapshots read into one configuration. Clones share immutable
/// source bytes and detach the outer array when either configuration appends.
nonisolated final class ConfigurationSources {
    typealias Layer = SettingsLayer<[UInt8]>
    private(set) var layers: [Layer]

    init(_ layers: [Layer] = []) { self.layers = layers }

    func append(path: UnsafeBufferPointer<UInt8>, bytes: UnsafeBufferPointer<UInt8>) {
        layers.append(.init(text: Array(bytes), path: Array(path)))
    }

    func append(_ other: ConfigurationSources) { layers.append(contentsOf: other.layers) }

    /// Migration requires UTF-8, while the terminal parser accepts arbitrary
    /// bytes. Preserve the legacy JSON decoder's type error for binary layers.
    func migrationLayers() throws -> [SettingsLayer<String>] {
        struct Position: CodingKey {
            let stringValue: String
            let intValue: Int?
            init(intValue: Int) { self.intValue = intValue; stringValue = "Index \(intValue)" }
            init(stringValue: String) { self.stringValue = stringValue; intValue = nil }
        }
        return try layers.enumerated().map { index, layer in
            func string(_ bytes: [UInt8], _ key: String) throws -> String {
                guard let value = String(validating: bytes, as: UTF8.self) else {
                    let path = [Position(intValue: index), Position(stringValue: key)]
                    throw DecodingError.typeMismatch(String.self, .init(codingPath: path, debugDescription: "Expected to decode String but found an array instead."))
                }
                return value
            }
            return try .init(text: string(layer.text, "text"), path: URL(fileURLWithPath: string(layer.path, "source")).path)
        }
    }
}

nonisolated func configSourcesCopy(_ source: UnsafeMutableRawPointer, _ destination: UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer {
    let source = Unmanaged<ConfigurationSources>.fromOpaque(source).takeUnretainedValue()
    if let destination {
        Unmanaged<ConfigurationSources>.fromOpaque(destination).takeUnretainedValue().append(source)
        return destination
    }
    return Unmanaged.passRetained(ConfigurationSources(source.layers)).toOpaque()
}

nonisolated func configSourcesRelease(_ handle: UnsafeMutableRawPointer) {
    Unmanaged<ConfigurationSources>.fromOpaque(handle).release()
}
