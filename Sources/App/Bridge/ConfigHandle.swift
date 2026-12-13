import Foundation

extension TerminalRuntime {
    /// Retains one immutable parser generation and its native settings projections.
    @MainActor final class ConfigHandle {
        private let displayValues: SettingsValues
        private let parsedTheme: Int8
        let storage: ConfigurationStorage
        var value: OptionGeneration { storage.value }
        lazy var paneStyle = PaneStyleUpdate(value)
        lazy var keyBindings = ConfigurationKeyBindings(storage)
        private let sourceSnapshot: ConfigurationSources?
        private(set) var settingsDiagnostics: [SettingsDiagnostic]
        var errors: [String] { settingsDiagnostics.map(\.rawMessage) }

        #if MISTTY_TESTING
        static var formattedEntryCallsForTesting = 0
        static var constructedHandlesForTesting = 0
        static var settingsLoadCallsForTesting = 0
        #endif

        /// Temporary settings parsers are created, read and freed on the calling
        /// executor. No raw handle leaves settingsProjection or crosses an await.
        private nonisolated static func makeSettingsConfig(input: SettingsPayload, source: URL, dark: Bool, cli: Bool = false) -> ConfigurationStorage? {
            compile(.init(input: .model(input, path: Array(source.path.utf8)), dark: dark, cli: cli, finalize: true))
        }

        private nonisolated static func compile(_ request: ConfigurationRequest) -> ConfigurationStorage? {
            try? ConfigurationStorage.compile(request, strict: false)
        }

        nonisolated static func settingsProjection(_ input: SettingsPayload, source: URL, fields: [SettingsField], dark: Bool) throws -> (values: [String: String], diagnostics: [SettingsDiagnostic]) {
            try Task.checkCancellation()
            guard let storage = Self.makeSettingsConfig(input: input, source: source, dark: dark) else {
                return ([:], [SettingsDiagnostic(kind: .core, message: "Unable to create the settings parser.")])
            }
            let config = storage.value
            var values: [String: String] = [:]
            let metadata = storage.metadata
            let display = SettingsValues(config)
            var errors = metadata.diagnostics.map(\.settings)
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
            #if MISTTY_TESTING
            Self.constructedHandlesForTesting += 1
            #endif
            self.storage = storage
            let value = storage.value
            let metadata = storage.metadata
            self.parsedTheme = metadata.theme
            self.displayValues = SettingsValues(value)
            self.settingsDiagnostics = metadata.diagnostics.map(\.settings)
            self.sourceSnapshot = metadata.sources
        }

        func replayIfNeeded(dark: Bool) -> ConfigHandle? {
            guard parsedTheme >= 0, (parsedTheme != 0) != dark else { return nil }
            return Self.compile(.init(input: .replay(value), dark: dark)).map(ConfigHandle.init(adopting:))
        }

        func keybindTrigger(for action: String) -> KeyTrigger {
            keyBindings.trigger(for: action)
        }

        func report(_ messages: [String]) {
            settingsDiagnostics.append(contentsOf: messages.map { SettingsDiagnostic(kind: .core, message: $0) })
        }

        func formattedEntry(_ key: String) -> String {
            #if MISTTY_TESTING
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
            try sourceSnapshot?.textLayers() ?? []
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
            #if MISTTY_TESTING
            settingsLoadCallsForTesting += 1
            #endif
            guard let cfg = Self.makeSettingsConfig(input: SettingsPayload(settings), source: source, dark: dark, cli: cli && hasCLIOverrides) else { return nil }
            return ConfigHandle(adopting: cfg)
        }

        /// Startup snapshots contain file input only. CLI overrides are applied
        /// afterward and never written into the shared successful snapshot.
        static func load(data: Data, source: URL, cli: Bool = false, dark: Bool = false) -> ConfigHandle? {
            let input = ConfigurationRequest.Input.bytes(data, path: Array(source.path.utf8))
            return compile(.init(input: input, dark: dark, cli: cli && !isRunningInXcode(), finalize: true)).map(ConfigHandle.init(adopting:))
        }

        static func load(at path: String?, finalize: Bool) -> ConfigHandle? {
            let input = path.map { ConfigurationRequest.Input.file(Array($0.utf8)) } ?? .defaults
            let config = compile(.init(input: input, cli: !isRunningInXcode(), finalize: finalize))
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
