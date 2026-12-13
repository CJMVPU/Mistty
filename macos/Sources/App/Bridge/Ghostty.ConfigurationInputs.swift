import GhosttyKit
import OSLog

nonisolated extension ConfigurationStorage {
    typealias InputBytes = UnsafeBufferPointer<UInt8>

    static func journals(_ config: ghostty_config_t) -> ghostty_option_journals_s {
        let layout = NativeOptions.shared.layout
        return .init(sources: (config + layout.sources).assumingMemoryBound(to: UnsafeMutableRawPointer?.self),
                     replay: (config + layout.replay).assumingMemoryBound(to: UnsafeMutableRawPointer?.self),
                     palette: (config + layout.palette).assumingMemoryBound(to: UInt8.self), palette_len: layout.palette_len)
    }

    static func diagnostics(_ config: ghostty_config_t) -> UnsafeMutablePointer<ghostty_config_diagnostics_s> {
        (config + NativeOptions.shared.layout.diagnostics).assumingMemoryBound(to: ghostty_config_diagnostics_s.self)
    }

    static func appendWarning(_ config: ghostty_config_t, _ bytes: UnsafePointer<UInt8>?, _ count: Int) -> Bool {
        var item = ghostty_diagnostic_s()
        item.detail = bytes.map { UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self) }
        item.detail_len = count
        return diagnostics(config).pointee.append(item)
    }

    static var optionFields: UnsafeBufferPointer<ghostty_config_field_s> {
        .init(start: NativeOptions.shared.catalog.fields, count: NativeOptions.shared.catalog.count)
    }

    static func assignOption(key: InputBytes, value: InputBytes?, line: Int, path: InputBytes?, into config: ghostty_config_t,
                             palette: UnsafePointer<ghostty_config_palette_target_s>? = nil) throws {
        var write = ghostty_option_write_s()
        write.config = config
        write.allocate_text = { context, length in
            let config = context!.assumingMemoryBound(to: ghostty_option_write_s.self).pointee.config!
            let handle = (config + NativeOptions.shared.layout.native_arena).load(as: UnsafeMutableRawPointer.self)
            return allocateConfigurationBytes(handle, length, 1)?.assumingMemoryBound(to: UInt8.self)
        }
        let status = withUnsafeMutablePointer(to: &write) { context in
            ConfigurationSchema.assign(key: key, value: value, fields: optionFields, palette: palette, config: config, context: context)
        }
        guard write.error_name != nil || status != 0 else { return }
        let failure = write.error_name.map { String(cString: $0) } ?? {
            switch status {
            case 1: "InvalidField"
            case 2: "ValueRequired"
            case 3: "InvalidValue"
            case 4: "InvalidFormat"
            case 5: "MissingUnit"
            case 6: "TooManyArguments"
            case 8: "UnclosedQuote"
            case 9: "UnfinishedEscape"
            case 10: "IllegalEscape"
            case 11: "InvalidString"
            case 12: "Utf8CannotEncodeSurrogateHalf"
            case 13: "NotImplemented"
            case 14: "Overflow"
            case 15: "InvalidAction"
            case 7: "OutOfMemory"
            default: "Unexpected"
            }
        }()
        if failure == "OutOfMemory" { throw ParseFailure(name: failure) }
        var message: [UInt8]
        switch failure {
        case "InvalidField": message = Array("unknown field".utf8)
        case "ValueRequired", "InvalidValue":
            if failure == "ValueRequired" {
                message = Array("value required".utf8)
            } else {
                message = Array("invalid value \"".utf8)
                if let value { message.append(contentsOf: value) } else { message.append(contentsOf: "null".utf8) }
                message.append(34)
            }
            if let field = ConfigurationSchema.field(key, in: optionFields), field.input.suggest_choices {
                message.append(contentsOf: ", valid values are: ".utf8)
                for (index, name) in ConfigurationSchema.choices(field.input).enumerated() {
                    if index > 0 { message.append(contentsOf: ", ".utf8) }
                    message.append(contentsOf: name)
                }
            }
        default: message = Array(("unknown error error." + failure).utf8)
        }
        try recordDiagnostic(on: config, key: key, message: message, path: path, line: line)
    }

    static func recordDiagnostic(on config: ghostty_config_t, key: InputBytes, message: [UInt8], path: InputBytes?, line: Int) throws {
        var item = ghostty_diagnostic_s()
        item.key = key.baseAddress.map { UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self) }
        item.key_len = key.count
        let stored = message.withUnsafeBytes { detail in
            item.detail = detail.bindMemory(to: CChar.self).baseAddress
            item.detail_len = detail.count
            if let path, !path.isEmpty {
                item.source = UnsafeRawPointer(path.baseAddress!).assumingMemoryBound(to: CChar.self)
                item.source_len = path.count
                item.location = 2
                item.line = line
            } else if path == nil, line > 0 {
                item.location = 1
                item.line = line
                return "cli".withCString {
                    item.source = $0
                    item.source_len = 3
                    return diagnostics(config).pointee.append(item)
                }
            }
            return diagnostics(config).pointee.append(item)
        }
        if !stored { throw ParseFailure(name: "OutOfMemory") }
    }

    static func expandPaths(in config: ghostty_config_t, base: InputBytes?) throws {
        guard let base else {
            guard let cwd = getcwd(nil, 0) else { throw ParseFailure(name: ConfigurationFile.openError(errno)) }
            defer { free(cwd) }
            return try expandPaths(in: config, base: .init(start: UnsafeRawPointer(cwd).assumingMemoryBound(to: UInt8.self), count: strlen(cwd)))
        }
        let empty: StaticString = ""
        let directoryBytes = base.baseAddress ?? empty.utf8Start
        let journal = journals(config).replay!
        journal.pointee = appendConfigurationReplay(journal.pointee, GHOSTTY_REPLAY_DIRECTORY, base.baseAddress, base.count)
        let fields = optionFields.filter { $0.input.kind == GHOSTTY_CONFIG_INPUT_PATH || $0.input.kind == GHOSTTY_CONFIG_INPUT_PATHS }
        for field in fields.sorted(by: { $0.order < $1.order }) {
            let slot = config.advanced(by: field.input.offset).assumingMemoryBound(to: ghostty_config_paths_s.self)
            let result = expandConfigurationPaths(slot, directoryBytes, base.count, diagnostics(config))
            if result != 0 { throw ParseFailure(name: result < 0 ? "OutOfMemory" : ConfigurationFile.openError(result)) }
        }
    }

    static func loadText(_ bytes: InputBytes, path: InputBytes, into value: ghostty_config_t) throws {
        try parseText(bytes, fd: -1, path: path, into: value, palette: nil)
        let base = path.lastIndex(of: 47).map { InputBytes(rebasing: path.prefix(max(1, $0))) }
        try expandPaths(in: value, base: base)
    }

    static func parseText(_ bytes: InputBytes, fd: Int32, path: InputBytes, into value: ghostty_config_t,
                          palette: UnsafePointer<ghostty_config_palette_target_s>?) throws {
        let owners = journals(value)
        var failure: Error?
        let result = parseConfigurationInput(bytes, fd: fd, path: path, sources: palette == nil ? owners.sources : nil, replay: owners.replay) { key, data, length, line in
            do {
                try assignOption(key: key, value: data.map { .init(start: $0, count: length) }, line: line, path: path, into: value, palette: palette)
                return true
            } catch { failure = error; return false }
        }
        switch result {
        case .complete: break
        case .assignmentFailed: if let failure { throw failure }
        case .tooLong, .readFailed:
            let reason = result == .tooLong ? "configuration line too long" : "cannot read configuration file"
            Logger(subsystem: "com.cjmvpu.cghostty", category: "config")
                .warning("\(reason, privacy: .public) in \(String(validating: path, as: UTF8.self) ?? "<path>", privacy: .public)")
        }
    }

    /// Keep recovery and include diagnostics through theme and appearance replays.
    static func warn(_ bytes: [UInt8], on value: ghostty_config_t, replay: Bool) throws {
        try bytes.withUnsafeBufferPointer {
            guard appendWarning(value, $0.baseAddress, $0.count) else { throw ParseFailure(name: "OutOfMemory") }
            if replay {
                let slot = journals(value).replay!
                slot.pointee = appendConfigurationReplay(slot.pointee, GHOSTTY_REPLAY_WARNING, $0.baseAddress, $0.count)
            }
        }
    }

    static func loadIncludes(into value: ghostty_config_t) throws {
        let descriptor = optionFields.first { $0.input.kind == GHOSTTY_CONFIG_INPUT_PATHS }!
        let includeSlot = value.advanced(by: descriptor.input.offset).assumingMemoryBound(to: ghostty_config_paths_s.self)
        let journal = journals(value).replay!
        let start = journal.pointee.map(countConfigurationReplay) ?? 0
        defer { if let owner = journal.pointee { finishConfigurationIncludes(owner, start) } }
        var failure: Error?
        func consume(_ operation: () throws -> Void) -> Bool {
            do { try operation(); return true } catch { failure = error; return false }
        }
        do {
            try ConfigurationIncludes.load { index in
                guard let address = includeSlot.pointee.owner else { return nil }
                let includes = ConfigurationPathList.borrow(address)
                guard includes.entries.indices.contains(index) else { return nil }
                let entry = includes.entries[index]
                return .init(path: Array(entry.bytes), optional: entry.optional)
            } visit: { entry, bytes in
                consume { try entry.path.withUnsafeBufferPointer { try loadText(bytes, path: $0, into: value) } }
            } report: { message in consume { try warn(message, on: value, replay: true) } }
        } catch {
            if let failure { throw failure }
            let name: String = switch error {
            case .read: "ReadFailed"
            case .outOfMemory: "OutOfMemory"
            case .systemResources: "SystemResources"
            case .accessDenied: "AccessDenied"
            case .unexpected, .callback: "Unexpected"
            }
            throw ParseFailure(name: name)
        }
    }

    static func applyModel(_ payload: SettingsPayload, path: InputBytes, to config: ghostty_config_t) throws {
        var failure: Error?
        let overrides = SettingsOverrides(apply: { operation, key, value in
            do {
                switch operation {
                case .userKey: return ConfigurationSchema.field(key, in: optionFields) == nil ? 1 : 0
                case .scalar:
                    if let error = ConfigurationSchema.scalarError(key, raw: value, fields: optionFields) {
                        try warn(Array(key) + ": ".utf8 + error.name.utf8, on: config, replay: false)
                        return 1
                    }
                case .load: try loadText(value, path: key, into: config)
                }
                return 0
            } catch { failure = error; return -1 }
        }, limit: ConfigurationText.maximumLineBytes)
        do {
            try overrides.load(payload, source: Array(path))
        } catch {
            if let failure { throw failure }
            let name: String = switch error {
            case .source: "InvalidSettingsSource"
            case .tooLong: "SettingTooLong"
            case .unknownSetting: "UnknownSetting"
            case .invalidValue: "InvalidSettingValue"
            case .callback: "Unexpected"
            }
            throw ParseFailure(name: name)
        }
    }

    /// Validate immutable inputs against both appearances. Apply the selected input to the
    /// real generation before CLI arguments so they can override it before finalization.
    static func applyRecord(_ bytes: InputBytes, path: InputBytes, to value: inout ghostty_config_t) throws {
        let archive: SettingsArchive
        do {
            archive = try SettingsDocumentReader(json: SettingsJSON(bytes), record: true).decode()
        } catch {
            throw ParseFailure(name: error.name)
        }
        func applyIfValid(_ input: SettingsPayload) throws -> Bool {
            func populate(_ destination: ghostty_config_t) throws -> Bool {
                do { try applyModel(input, path: path, to: destination); return true } catch let error as ParseFailure {
                    if error.name == "OutOfMemory" { throw error }
                    return false
                }
            }
            // A rejected or partially written input must never mutate the caller's generation.
            var candidate = try openGeneration(dark: false)
            defer { disposeGeneration(candidate) }
            guard try populate(candidate) else { return false }
            for dark in [false, true] {
                var temporary = try openGeneration(dark: dark)
                defer { disposeGeneration(temporary) }
                guard try populate(temporary) else { return false }
                try finalizeGeneration(&temporary)
                if diagnostics(temporary).pointee.count != 0 { return false }
            }
            swap(&value, &candidate)
            return true
        }
        if try applyIfValid(archive.record.current) { return }
        if let previous = archive.record.previous, try applyIfValid(previous) {
            try warn(Array("Invalid settings; using the previous successful settings.".utf8), on: value, replay: true)
        } else {
            try warn(Array("Invalid settings; using built-in defaults. Open Settings to repair.".utf8), on: value, replay: true)
        }
    }
}
