import Foundation
import GhosttyKit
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
    var replay: ghostty_config_t?
}

/// One frozen configuration, its borrowed engine projections and its owned input sources.
nonisolated final class ConfigurationStorage: @unchecked Sendable {
    let value: ghostty_config_t
    let allocation: ghostty_config_storage_s
    private let buffers: ConfigurationSessionBuffers
    var selectionPolicy: SessionSelectionPolicy { buffers.selection }
    var metadata: ghostty_config_metadata_s { allocation.metadata }
    struct ParseFailure: Error { let name: String }

    private init(_ value: ghostty_config_t, projection: ghostty_config_storage_s, buffers: ConfigurationSessionBuffers) {
        self.buffers = buffers
        self.value = value
        allocation = projection
    }

    deinit { Self.disposeGeneration(value) }

    static func compileStrict(_ request: inout ConfigurationRequest) throws -> ConfigurationStorage {
        try compile(request, strict: true)
    }

    static func openGeneration(dark: Bool) throws -> ghostty_config_t {
        _ = ApplicationProcess.inheritedLimits
        _ = launchEnvironment
        let layout = NativeOptions.shared.layout
        var memory: UnsafeMutableRawPointer?
        guard posix_memalign(&memory, layout.alignment, layout.size) == 0, let memory else { throw ParseFailure(name: "OutOfMemory") }
        memory.copyMemory(from: layout.defaults, byteCount: layout.size)
        let arena = Unmanaged.passRetained(ConfigurationArena()).toOpaque()
        (memory + layout.native_arena).storeBytes(of: arena, as: UnsafeMutableRawPointer.self)
        (memory + layout.appearance).storeBytes(of: UInt8(dark ? 1 : 0), as: UInt8.self)
        let keybind = fieldAddress("keybind", in: memory).assumingMemoryBound(to: NativeBindingSet.Handle.self)
        keybind.pointee = .passRetained(NativeBindingSet(preset: true))
        return memory
    }

    static func disposeGeneration(_ value: ghostty_config_t) {
        let layout = NativeOptions.shared.layout
        diagnostics(value).pointee.release()
        for field in optionFields {
            let slot = value + field.input.offset
            switch field.input.kind {
            case GHOSTTY_CONFIG_INPUT_BINDINGS:
                slot.load(as: NativeBindingSet.Handle.self)?.release()
            case GHOSTTY_CONFIG_INPUT_COMMAND: slot.assumingMemoryBound(to: ghostty_launch_command_s.self).pointee.release()
            case GHOSTTY_CONFIG_INPUT_STRINGS: slot.load(as: ghostty_config_strings_s.self).owner.map(releaseConfigurationStrings)
            case GHOSTTY_CONFIG_INPUT_ENV: slot.load(as: UnsafeMutableRawPointer?.self).map(releaseConfigurationEnvironment)
            case GHOSTTY_CONFIG_INPUT_THEME:
                let theme = slot.load(as: ghostty_config_theme_s.self)
                theme.light.releaseBytes()
                theme.dark.releaseBytes()
            case GHOSTTY_CONFIG_INPUT_DIRECTORY: slot.load(as: ghostty_config_directory_s.self).path.releaseBytes()
            case GHOSTTY_CONFIG_INPUT_BOUNDARIES: free(slot.load(as: ghostty_config_boundaries_s.self).points)
            case GHOSTTY_CONFIG_INPUT_SOURCES: slot.load(as: ghostty_config_sources_field_s.self).owner.map(releaseInitialInputs)
            case GHOSTTY_CONFIG_INPUT_FONT_AXES: free(slot.load(as: ghostty_config_axes_s.self).axes)
            case GHOSTTY_CONFIG_INPUT_FONT_MAP, GHOSTTY_CONFIG_INPUT_CLIPBOARD_MAP: slot.load(as: ghostty_config_mappings_s.self).owner.map(releaseConfigurationMappings)
            case GHOSTTY_CONFIG_INPUT_PATH, GHOSTTY_CONFIG_INPUT_PATHS: slot.load(as: ghostty_config_paths_s.self).owner.map(releaseConfigurationPaths)
            default: break
            }
        }
        if let plan = (value + layout.font_plan).load(as: UnsafeMutableRawPointer?.self) { Unmanaged<FontGridPlan>.fromOpaque(plan).release() }
        let owners = journals(value)
        owners.replay.pointee.map(releaseConfigurationReplay)
        owners.sources.pointee.map(configSourcesRelease)
        Unmanaged<ConfigurationArena>.fromOpaque((value + layout.native_arena).load(as: UnsafeRawPointer.self)).release()
        free(value)
    }

    static func project(_ value: ghostty_config_t, buffers: ConfigurationSessionBuffers) throws -> ghostty_config_storage_s {
        var view = ghostty_config_storage_s()
        let reader = ConfigurationDisplay(config: value, fields: optionFields)
        view.metadata = reader.metadata(layout: NativeOptions.shared.layout, catalog: NativeOptions.shared.catalog)
        do { view.session = try reader.session(layout: NativeOptions.shared.layout, catalog: NativeOptions.shared.catalog, buffers: buffers) } catch {
            throw ParseFailure(name: "OutOfMemory")
        }
        view.font_points = view.session.layout.points
        let plan = ConfigurationFontPlan(config: value, fields: optionFields).make(resources: NativeOptions.shared.catalog.fonts.pointee)
        let slot = (value + NativeOptions.shared.layout.font_plan).assumingMemoryBound(to: UnsafeMutableRawPointer?.self)
        if let previous = slot.pointee { Unmanaged<FontGridPlan>.fromOpaque(previous).release() }
        slot.pointee = Unmanaged.passRetained(plan).toOpaque()
        view.font_plan = slot.pointee
        view.display = reader.read()
        return view
    }

    static func compile(_ request: ConfigurationRequest, strict: Bool) throws -> ConfigurationStorage {
        let dark = (request.replay != nil || request.input == .bytes || request.input == .model) && request.dark
        var value = try openGeneration(dark: dark)
        var published = false
        defer { if !published { disposeGeneration(value) } }

        func stage(_ name: String, _ operation: () throws -> Void) throws {
            do { try operation() } catch let error as ParseFailure {
                if strict { throw error }
                if name == "source" && request.input == .model {
                    try warn(Array(("Unable to parse application settings: " + error.name).utf8), on: value, replay: false)
                } else if name == "source" && request.input == .bytes {
                    try? warn(Array(("unable to read saved configuration: error." + error.name).utf8), on: value, replay: false)
                } else {
                    Logger(subsystem: "com.cjmvpu.cghostty", category: "config")
                        .error("Configuration stage \(name, privacy: .public) failed: \(error.name, privacy: .public)")
                }
            }
        }

        if let source = request.replay {
            let previous = journals(source)
            if let journal = previous.replay.pointee { try restore(journal, from: 0, dark: dark, into: value) }
            if let sources = previous.sources.pointee {
                let destination = journals(value).sources!
                destination.pointee = configSourcesCopy(sources, destination.pointee)
            }
            try finalizeGeneration(&value)
        } else {
            try stage("source") { try readSource(request, into: &value) }
            if request.input != .themeFile {
                if request.cli { try stage("cli") { try applyArguments(to: &value) } }
                if request.input != .model || request.cli { try stage("includes") { try loadIncludes(into: value) } }
                if request.finalize { try stage("finalize") { try finalizeGeneration(&value) } }
            }
        }
        let buffers = ConfigurationSessionBuffers()
        let projection = try project(value, buffers: buffers)
        published = true
        return ConfigurationStorage(value, projection: projection, buffers: buffers)
    }

    private static func readSource(_ request: ConfigurationRequest, into value: inout ghostty_config_t) throws {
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
            result = ConfigurationFile.loadUserSources(settings: ConfigurationPath.settings.supportURL(bundleIdentifier: bundle),
                                                       legacy: { ConfigurationPath.legacy.supportURL(bundleIdentifier: bundle) }, consume: { kind, path, bytes in
                consume {
                    switch kind {
                    case .record:
                        do { try applyRecord(bytes, path: path, to: &value) } catch let error as ParseFailure {
                            try warn(Array(("unable to read application settings: error." + error.name).utf8), on: value, replay: false)
                        }
                    case .legacy: try loadText(bytes, path: path, into: value)
                    case .diagnostic: try warn(Array(bytes), on: value, replay: false)
                    }
                }
            })
        case .file, .themeFile:
            guard let path else { throw ParseFailure(name: "FileNotFound") }
            result = ConfigurationFile.load(path, isDefault: false) { bytes in
                consume { try loadText(bytes, path: path, into: value) }
            } diagnose: { message in consume { try warn(message, on: value, replay: false) } }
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
        case .pathUnavailable: throw ParseFailure(name: "AppleAPIFailed")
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
