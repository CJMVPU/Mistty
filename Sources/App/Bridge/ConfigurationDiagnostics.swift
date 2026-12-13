/// CLI output preserves the original bytes, even for non-UTF-8 paths.
nonisolated struct ConfigurationDiagnostic: Sendable {
    enum Origin: Sendable {
        case none
        case commandLine
        case file([UInt8])

        var bytes: [UInt8]? {
            switch self {
            case .none: nil
            case .commandLine: Array("cli".utf8)
            case .file(let path): path
            }
        }
    }

    var key = [UInt8]()
    let message: [UInt8]
    var origin = Origin.none
    var line = 0

    var settings: SettingsDiagnostic {
        var value = SettingsDiagnostic(key: key.isEmpty ? nil : configurationString(key), kind: .core, message: configurationString(message))
        value.source = origin.bytes.flatMap { String(validating: $0, as: UTF8.self) }
        value.line = UInt(line)
        return value
    }
}

/// Match the previous C string display boundary, including replacement of invalid UTF-8.
nonisolated func configurationString(_ bytes: some Collection<UInt8>) -> String {
    // swiftlint:disable:next optional_data_string_conversion
    String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
}
