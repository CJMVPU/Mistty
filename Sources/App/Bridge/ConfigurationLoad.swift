import Foundation
import OSLog

/// File paths and input bytes remain valid across the entire compilation,
/// including appearance replay and error recovery.
nonisolated struct ConfigurationRequest {
    enum Input {
        case defaults
        case empty
        case file([UInt8])
        case themeFile([UInt8])
        case bytes(Data, path: [UInt8])
        case model(SettingsPayload, path: [UInt8])
        case replay(OptionGeneration)
    }
    var input = Input.defaults
    var needsIncludes: Bool {
        if case .model = input { return cli }
        return true
    }
    var dark = false
    var cli = false
    var finalize = false
}

/// Mutable while compiling, then retained by the published configuration.
/// Scalars use the schema's encoded bits. Other fields retain Swift values
/// so copies of the projected session and display can outlive their parser.
nonisolated final class OptionGeneration {
    private var scalars = NativeOptions.shared.defaults
    var text = [Int: [UInt8]]()
    var metrics = [Int: ConfigMetric]()
    var palette = ConfigurationPalette()
    var diagnostics = [ConfigurationDiagnostic]()
    var command = LaunchCommand.unset
    var initialCommand = LaunchCommand.unset
    var directory = ConfigDirectory()
    var theme = ConfigTheme()
    var quickSize = QuickTerminalSize()
    var scrollMultiplier = ScrollMultiplier(precision: 1, discrete: 3)
    var remaps = ConfigKeyRemaps()
    var links = true
    let dark: Bool
    var themeDependent = false
    let replay = ConfigurationReplay()
    var sources: ConfigurationSources?
    var bindings = NativeBindingSet(preset: true)
    var boundaries = ConfigBoundaries()
    var fontAxes = [Int: [RasterFontAxis]]()
    var environment = ConfigurationEnvironment()
    var inputs = ConfigurationInitialInputs()
    var fontMappings = [CodepointMapping.Row]()
    var clipboardMappings = [CodepointMapping.Row]()
    var strings = [Int: ConfigurationStrings]()
    var paths = [Int: ConfigurationPathList]()
    var replaceFamilies = Set<Int>()

    init(dark: Bool) { self.dark = dark }

    subscript(_ field: ConfigField) -> UInt64 {
        get {
            precondition(field.input.scalar_bytes > 0)
            return scalars[field.order]
        }
        set { scalars[field.order] = newValue & field.input.scalarMask }
    }

    subscript(_ key: String) -> UInt64 {
        get { self[NativeOptions.shared.byName[key]!] }
        set { self[NativeOptions.shared.byName[key]!] = newValue }
    }

    func copySources(from original: OptionGeneration) {
        guard let prior = original.sources else { return }
        if let sources { sources.append(prior) } else { sources = ConfigurationSources(prior.layers) }
    }
}

/// One frozen configuration with its session, display and input projections.
nonisolated final class ConfigurationStorage: @unchecked Sendable {
    let value: OptionGeneration
    let allocation: ConfigStorage
    var selectionPolicy: SessionSelectionPolicy { allocation.selection }
    var metadata: ConfigMetadata { allocation.metadata }
    struct ParseFailure: Error { let name: String }

    private init(_ value: OptionGeneration, projection: ConfigStorage) {
        self.value = value
        allocation = projection
    }

    static func compileStrict(_ request: ConfigurationRequest) throws -> ConfigurationStorage {
        try compile(request, strict: true)
    }

    static func openGeneration(dark: Bool) -> OptionGeneration {
        _ = ApplicationProcess.inheritedLimits
        _ = launchEnvironment
        return OptionGeneration(dark: dark)
    }

    static func project(_ value: OptionGeneration) -> ConfigStorage {
        let reader = ConfigurationDisplay(config: value)
        let metadata = reader.metadata()
        var selection = SessionSelectionPolicy()
        let session = reader.session(selection: &selection)
        let plan = ConfigurationFontPlan(config: value).make(resources: RenderResources.fonts)
        return ConfigStorage(
            metadata: metadata,
            session: session,
            selection: selection,
            background: reader.colorValue("background"),
            display: reader.readSnapshot(),
            fontPlan: plan,
            font_points: session.layout.points
        )
    }

    static func compile(_ request: ConfigurationRequest, strict: Bool) throws -> ConfigurationStorage {
        let dark = request.dark
        var value = openGeneration(dark: dark)

        func stage(_ name: String, _ operation: () throws -> Void) throws {
            do { try operation() } catch let error as ParseFailure {
                if strict { throw error }
                if name == "source", case .model = request.input {
                    warn(Array(("Unable to parse application settings: " + error.name).utf8), on: value, replay: false)
                } else if name == "source", case .bytes = request.input {
                    warn(Array(("unable to read saved configuration: error." + error.name).utf8), on: value, replay: false)
                } else {
                    Logger(subsystem: "com.cjmvpu.mistty", category: "config")
                        .error("Configuration stage \(name, privacy: .public) failed: \(error.name, privacy: .public)")
                }
            }
        }

        if case let .replay(source) = request.input {
            restore(source.replay, from: 0, dark: dark, into: value)
            value.copySources(from: source)
            try finalizeGeneration(&value)
        } else {
            try stage("source") { try readSource(request, into: &value) }
            if case .themeFile = request.input { return ConfigurationStorage(value, projection: project(value)) }
            if request.cli { try stage("cli") { try applyArguments(to: &value) } }
            if request.needsIncludes { try stage("includes") { try loadIncludes(into: value) } }
            if request.finalize { try stage("finalize") { try finalizeGeneration(&value) } }
        }
        return ConfigurationStorage(value, projection: project(value))
    }

    private static func readSource(_ request: ConfigurationRequest, into value: inout OptionGeneration) throws {
        // File readers borrow their byte buffers during the visit. Propagate the consumer's
        // failure after the reader has released its descriptor.
        var failure: Error?
        func consume(_ operation: () throws -> Void) {
            do { try operation() } catch { failure = error }
        }
        let result: ConfigurationFile.LoadResult
        switch request.input {
        case .defaults:
            let bundle = configurationBundleIdentifier
            result = .success
            let settings = ConfigurationPath.settings.supportURL(bundleIdentifier: bundle)
            ConfigurationFile.loadSettings(settings) { kind, path, bytes in
                consume {
                    switch kind {
                    case .record:
                        do { try applyRecord(bytes, path: path, to: &value) } catch let error as ParseFailure {
                            warn(Array(("unable to read application settings: error." + error.name).utf8), on: value, replay: false)
                        }
                    case .diagnostic: warn(Array(bytes), on: value, replay: false)
                    }
                }
            }
        case .file(let name), .themeFile(let name):
            result = name.withUnsafeBufferPointer { path in
                ConfigurationFile.load(path) { bytes in
                    consume { try loadText(bytes, path: path, into: value) }
                }
            }
        case .bytes(let data, let name):
            guard !data.isEmpty else { return }
            try name.withUnsafeBufferPointer { path in
                try data.withUnsafeBytes { try loadText($0.bindMemory(to: UInt8.self), path: path, into: value) }
            }
            return
        case .model(let model, let name):
            try name.withUnsafeBufferPointer { try applyModel(model, path: $0, to: value) }
            return
        case .empty: return
        case .replay: preconditionFailure("Replay is handled before reading files")
        }
        switch result {
        case .success: if let failure { throw failure }
        case .notFile: break
        case .missing: throw ParseFailure(name: "FileNotFound")
        case .empty: throw ParseFailure(name: "FileIsEmpty")
        case .failed: throw ParseFailure(name: "FileOpenFailed")
        case .outOfMemory: throw ParseFailure(name: "OutOfMemory")
        case .readFailed: throw ParseFailure(name: "ReadFailed")
        }
    }

    static func themeBackground(path: [UInt8]) throws -> (red: UInt8, green: UInt8, blue: UInt8) {
        let storage = try compileStrict(.init(input: .themeFile(path)))
        let rgb = storage.allocation.background
        return (rgb.r, rgb.g, rgb.b)
    }
}

nonisolated struct ConfigMetadata {
    var diagnostics = [ConfigurationDiagnostic]()
    var sources: ConfigurationSources?
    var theme: Int8 = 0
}
