import Foundation
import OSLog

/// Source arguments are borrowed only while their owner synchronously compiles a generation.
nonisolated struct ConfigurationRequest {
    enum Input { case defaults, file, bytes, model, themeFile }
    var path: UnsafePointer<CChar>?
    var bytes: UnsafePointer<UInt8>?
    var length = 0
    var model: SettingsPayload?
    var input = Input.defaults
    var dark = false
    var cli = false
    var finalize = false
    var replay: OptionGeneration?
}

/// Mutable while compiling, then retained by the published configuration.
/// The byte buffer holds only fixed-layout values. Collection keys are schema
/// ordinals, so multiple fields of one kind have independent Swift storage.
nonisolated final class OptionGeneration {
    let bytes: UnsafeMutableRawPointer
    let dark: Bool
    var themeDependent = false
    let arena = ConfigurationArena()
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

    var palette: UnsafeMutableBufferPointer<UInt8> {
        let layout = NativeOptions.shared.layout
        return .init(start: (bytes + layout.palette).assumingMemoryBound(to: UInt8.self), count: layout.palette_len)
    }

    init(dark: Bool) throws {
        let layout = NativeOptions.shared.layout
        var memory: UnsafeMutableRawPointer?
        guard posix_memalign(&memory, layout.alignment, layout.size) == 0, let memory else {
            throw ConfigurationStorage.ParseFailure(name: "OutOfMemory")
        }
        memory.copyMemory(from: layout.defaults, byteCount: layout.size)
        bytes = memory
        self.dark = dark
    }

    func copySources(from original: OptionGeneration) {
        guard let prior = original.sources else { return }
        if let sources { sources.append(prior) } else { sources = ConfigurationSources(prior.layers) }
    }

    deinit {
        (bytes + NativeOptions.shared.layout.diagnostics).assumingMemoryBound(to: ConfigDiagnostics.self).pointee.release()
        for field in NativeOptions.shared.ownedFields {
            let slot = bytes + field.input.offset
            switch field.input.kind {
            case .command: slot.assumingMemoryBound(to: LaunchCommand.self).pointee.release()
            case .theme:
                let theme = slot.load(as: ConfigTheme.self)
                theme.light.releaseBytes()
                theme.dark.releaseBytes()
            case .directory: slot.load(as: ConfigDirectory.self).path.releaseBytes()
            default: break
            }
        }
        free(bytes)
    }
}

/// One frozen configuration, its borrowed engine projections and its owned input sources.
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

    static func compileStrict(_ request: inout ConfigurationRequest) throws -> ConfigurationStorage {
        try compile(request, strict: true)
    }

    static func openGeneration(dark: Bool) throws -> OptionGeneration {
        _ = ApplicationProcess.inheritedLimits
        _ = launchEnvironment
        return try OptionGeneration(dark: dark)
    }

    static func project(_ value: OptionGeneration) -> ConfigStorage {
        var view = ConfigStorage()
        let reader = ConfigurationDisplay(config: value, fields: optionFields)
        view.metadata = reader.metadata(layout: NativeOptions.shared.layout, catalog: NativeOptions.shared.catalog)
        view.session = reader.session(layout: NativeOptions.shared.layout, catalog: NativeOptions.shared.catalog, selection: &view.selection)
        view.font_points = view.session.layout.points
        let plan = ConfigurationFontPlan(config: value, fields: optionFields).make(resources: NativeOptions.shared.catalog.fonts.pointee)
        view.fontPlan = plan
        view.display = reader.read()
        return view
    }

    static func compile(_ request: ConfigurationRequest, strict: Bool) throws -> ConfigurationStorage {
        let dark = (request.replay != nil || request.input == .bytes || request.input == .model) && request.dark
        var value = try openGeneration(dark: dark)

        func stage(_ name: String, _ operation: () throws -> Void) throws {
            do { try operation() } catch let error as ParseFailure {
                if strict { throw error }
                if name == "source" && request.input == .model {
                    try warn(Array(("Unable to parse application settings: " + error.name).utf8), on: value, replay: false)
                } else if name == "source" && request.input == .bytes {
                    try? warn(Array(("unable to read saved configuration: error." + error.name).utf8), on: value, replay: false)
                } else {
                    Logger(subsystem: "com.cjmvpu.mistty", category: "config")
                        .error("Configuration stage \(name, privacy: .public) failed: \(error.name, privacy: .public)")
                }
            }
        }

        if let source = request.replay {
            try restore(source.replay, from: 0, dark: dark, into: value)
            value.copySources(from: source)
            try finalizeGeneration(&value)
        } else {
            try stage("source") { try readSource(request, into: &value) }
            if request.input != .themeFile {
                if request.cli { try stage("cli") { try applyArguments(to: &value) } }
                if request.input != .model || request.cli { try stage("includes") { try loadIncludes(into: value) } }
                if request.finalize { try stage("finalize") { try finalizeGeneration(&value) } }
            }
        }
        return ConfigurationStorage(value, projection: project(value))
    }

    private static func readSource(_ request: ConfigurationRequest, into value: inout OptionGeneration) throws {
        typealias Bytes = UnsafeBufferPointer<UInt8>
        let path = request.path.map { Bytes(start: UnsafeRawPointer($0).assumingMemoryBound(to: UInt8.self), count: strlen($0)) }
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
                            try warn(Array(("unable to read application settings: error." + error.name).utf8), on: value, replay: false)
                        }
                    case .diagnostic: try warn(Array(bytes), on: value, replay: false)
                    }
                }
            }
        case .file, .themeFile:
            guard let path else { throw ParseFailure(name: "FileNotFound") }
            result = ConfigurationFile.load(path) { bytes in
                consume { try loadText(bytes, path: path, into: value) }
            }
        case .bytes:
            if request.length > 0, let path {
                try loadText(.init(start: request.bytes, count: request.length), path: path, into: value)
            }
            return
        case .model:
            guard let path else { throw ParseFailure(name: "FileNotFound") }
            guard let model = request.model else { throw ParseFailure(name: "InvalidSettingsSource") }
            try applyModel(model, path: path, to: value)
            return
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
        try (path + [0]).withUnsafeBytes { bytes in
            var request = ConfigurationRequest()
            request.path = bytes.baseAddress!.assumingMemoryBound(to: CChar.self)
            request.input = .themeFile
            let storage = try compileStrict(&request)
            let rgb = storage.allocation.display.background
            return (rgb.r, rgb.g, rgb.b)
        }
    }
}

nonisolated struct ConfigMetadata {
    var diagnostics: UnsafePointer<DiagnosticRecord>! = nil
    var count: Int = 0
    var sources: ConfigurationSources?
    var theme: Int8 = 0
    var fields: UnsafePointer<ConfigField>! = nil
    var field_count: Int = 0
}
