import Foundation
import GhosttyKit

extension Ghostty {
    /// Retains one immutable parser generation and its native settings projections.
    @MainActor final class ConfigHandle {
        private let displayValues: SettingsValues
        private let parsedTheme: Int8
        let storage: ConfigurationStorage
        var value: ghostty_config_t { storage.value }
        lazy var keyBindings = ConfigurationKeyBindings(storage)
        private let sourceSnapshot: ConfigurationSources?
        private(set) var settingsDiagnostics: [SettingsDiagnostic]
        var errors: [String] { settingsDiagnostics.map(\.rawMessage) }

        #if CGHOSTTY_TESTING
        static var formattedEntryCallsForTesting = 0
        static var constructedHandlesForTesting = 0
        static var settingsLoadCallsForTesting = 0
        #endif

        /// Temporary settings parsers are created, read and freed on the calling
        /// executor. No raw handle leaves settingsProjection or crosses an await.
        private nonisolated static func makeSettingsConfig(input: SettingsPayload, source: URL, dark: Bool, cli: Bool = false) -> ConfigurationStorage? {
            source.path.withCString { path in
                var request = ConfigurationRequest(path: path, model: input, input: .model, dark: dark, cli: cli, finalize: true)
                return compile(&request)
            }
        }

        private nonisolated static func compile(_ request: inout ConfigurationRequest) -> ConfigurationStorage? {
            try? ConfigurationStorage.compile(request, strict: false)
        }

        nonisolated static func settingsProjection(_ input: SettingsPayload, source: URL, fields: [SettingsField], dark: Bool) throws -> (values: [String: String], diagnostics: [SettingsDiagnostic]) {
            try Task.checkCancellation()
            guard let storage = Self.makeSettingsConfig(input: input, source: source, dark: dark) else {
                return ([:], [SettingsDiagnostic(kind: .core, message: "Unable to create the settings parser.")])
            }
            defer { withExtendedLifetime(storage) {} }
            let config = storage.value
            var values: [String: String] = [:]
            let metadata = storage.metadata
            let display = SettingsValues(config, metadata)
            var errors = diagnostics(metadata)
            for field in fields {
                try Task.checkCancellation()
                guard let entry = display.formatted(field.key) else {
                    errors.append(SettingsDiagnostic(key: field.key, kind: .core, message: "Unable to read the setting value."))
                    values[field.key] = ""
                    continue
                }
                values[field.key] = SettingsField.values(from: entry).joined(separator: "\n")
            }
            return (values, errors)
        }

        init(adopting storage: ConfigurationStorage) {
            #if CGHOSTTY_TESTING
            Self.constructedHandlesForTesting += 1
            #endif
            self.storage = storage
            let value = storage.value
            let metadata = storage.metadata
            self.parsedTheme = metadata.theme
            self.displayValues = SettingsValues(value, metadata)
            self.settingsDiagnostics = Self.diagnostics(metadata)
            self.sourceSnapshot = metadata.sources.map { Unmanaged<ConfigurationSources>.fromOpaque($0).takeUnretainedValue() }
        }

        func replayIfNeeded(dark: Bool) -> ConfigHandle? {
            guard parsedTheme >= 0, (parsedTheme != 0) != dark else { return nil }
            var request = ConfigurationRequest()
            request.replay = value
            request.dark = dark
            return withExtendedLifetime(storage) { Self.compile(&request).map(ConfigHandle.init(adopting:)) }
        }

        func keybindTrigger(for action: String) -> ghostty_input_trigger_s {
            keyBindings.trigger(for: action)
        }

        private nonisolated static func diagnostics(_ metadata: ghostty_config_metadata_s) -> [SettingsDiagnostic] {
            UnsafeBufferPointer(start: metadata.diagnostics, count: metadata.count).map(SettingsDiagnostic.init(core:))
        }

        func report(_ messages: [String]) {
            settingsDiagnostics.append(contentsOf: messages.map { SettingsDiagnostic(kind: .core, message: $0) })
        }

        func formattedEntry(_ key: String) -> String {
            #if CGHOSTTY_TESTING
            Self.formattedEntryCallsForTesting += 1
            #endif
            guard let entry = displayValues.formatted(key) else {
                settingsDiagnostics.append(SettingsDiagnostic(key: key, kind: .core, message: "Unable to read the setting value."))
                return ""
            }
            return entry
        }

        func hasSameSettings(as other: ConfigHandle) -> Bool { displayValues.hasSameSettings(as: other.displayValues) }

        /// Exact bytes captured by the parser, not paths reconstructed from the
        /// final config-file value or files reopened after validation.
        func sourceFiles() throws -> [SettingsStore.Layer] {
            try sourceSnapshot?.migrationLayers() ?? []
        }

        static var hasCLIOverrides: Bool {
            !isRunningInXcode() && hasConfigurationArguments(CommandLine.arguments)
        }

        nonisolated static func hasConfigurationArguments(_ argv: [String]) -> Bool {
            // Skip argv[0] and +actions exactly as the configuration parser does.
            argv.dropFirst().contains { $0.utf8.first != UInt8(ascii: "+") }
        }

        typealias SettingsRecoverySource = SettingsGeneration

        static func settingsRecoverySource(currentValid: Bool, previousValid: Bool) -> SettingsRecoverySource {
            .select(current: currentValid, previous: previousValid)
        }

        static func load(settings: SettingsStore.Input, source: URL, cli: Bool = false, dark: Bool = false) -> ConfigHandle? {
            #if CGHOSTTY_TESTING
            settingsLoadCallsForTesting += 1
            #endif
            guard let cfg = Self.makeSettingsConfig(input: SettingsPayload(settings), source: source, dark: dark, cli: cli && hasCLIOverrides) else { return nil }
            return ConfigHandle(adopting: cfg)
        }

        /// Startup snapshots contain file input only. CLI overrides are applied
        /// afterward and never written into the shared successful snapshot.
        static func load(data: Data, source: URL, cli: Bool = false, dark: Bool = false) -> ConfigHandle? {
            source.path.withCString { path in
                data.withUnsafeBytes { bytes in
                    var request = ConfigurationRequest(path: path, bytes: bytes.bindMemory(to: UInt8.self).baseAddress, length: bytes.count, model: nil,
                                                          input: .bytes, dark: dark, cli: cli && !isRunningInXcode(), finalize: true, replay: nil)
                    return compile(&request).map(ConfigHandle.init(adopting:))
                }
            }
        }

        static func load(at path: String?, finalize: Bool) -> ConfigHandle? {
            func loadPath(_ bytes: UnsafePointer<CChar>?) -> ConfigurationStorage? {
                var request = ConfigurationRequest(path: bytes, bytes: nil, length: 0, model: nil,
                                                       input: bytes == nil ? .defaults : .file,
                                                       dark: false, cli: !isRunningInXcode(), finalize: finalize, replay: nil)
                return compile(&request)
            }
            let config = path.map { $0.withCString(loadPath) } ?? loadPath(nil)
            guard let cfg = config else {
                logger.critical("Failed to allocate the terminal configuration")
                return nil
            }
            // Log any configuration errors. These will be automatically shown in a
            // pop-up window too.
            let result = ConfigHandle(adopting: cfg)
            let errors = result.errors
            if !errors.isEmpty {
                logger.warning("config error: \(errors.count, privacy: .public) configuration errors on reload")
                for message in errors {
                    logger.warning("config error: \(message, privacy: .public)")
                }
            }

            return result
        }

    }
}

nonisolated extension SettingsDiagnostic {
    init(core: ghostty_diagnostic_s) {
        let field = String(cString: core.key)
        key = field.isEmpty ? nil : field
        kind = .core
        message = String(cString: core.detail)
        if let path = core.source, core.source_len > 0 {
            source = String(bytes: UnsafeRawBufferPointer(start: path, count: Int(core.source_len)), encoding: .utf8)
        }
        line = UInt(bitPattern: core.line)
    }

}
