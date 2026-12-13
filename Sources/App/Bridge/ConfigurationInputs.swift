import OSLog

nonisolated extension ConfigurationStorage {
    typealias InputBytes = UnsafeBufferPointer<UInt8>

    static func diagnostics(_ config: OptionGeneration) -> UnsafeMutablePointer<ConfigDiagnostics> {
        (config.bytes + NativeOptions.shared.layout.diagnostics).assumingMemoryBound(to: ConfigDiagnostics.self)
    }

    static func appendWarning(_ config: OptionGeneration, _ bytes: UnsafePointer<UInt8>?, _ count: Int) -> Bool {
        var item = DiagnosticRecord()
        item.detail = bytes.map { UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self) }
        item.detail_len = count
        return diagnostics(config).pointee.append(item)
    }

    static var optionFields: UnsafeBufferPointer<ConfigField> {
        .init(start: NativeOptions.shared.catalog.fields, count: NativeOptions.shared.catalog.count)
    }

    static func assignOption(key: InputBytes, value: InputBytes?, line: Int, path: InputBytes?, into config: OptionGeneration,
                             palette: UnsafePointer<ConfigPaletteTarget>? = nil) throws {
        if key.elementsEqual(RetiredSetting.cursorMode.utf8) { return }
        let status = ConfigurationSchema.assign(key: key, value: value, fields: optionFields, palette: palette, config: config)
        guard status != 0 else { return }
        let failure: String = {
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

    static func recordDiagnostic(on config: OptionGeneration, key: InputBytes, message: [UInt8], path: InputBytes?, line: Int) throws {
        var item = DiagnosticRecord()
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

    static func expandPaths(in config: OptionGeneration, base: InputBytes?) throws {
        guard let base else {
            guard let cwd = getcwd(nil, 0) else { throw ParseFailure(name: ConfigurationFile.openError(errno)) }
            defer { free(cwd) }
            return try expandPaths(in: config, base: .init(start: UnsafeRawPointer(cwd).assumingMemoryBound(to: UInt8.self), count: strlen(cwd)))
        }
        let empty: StaticString = ""
        let directoryBytes = base.baseAddress ?? empty.utf8Start
        config.replay.append(.directory, payload: base)
        let fields = optionFields.filter { $0.input.kind == ConfigFieldKind.path || $0.input.kind == ConfigFieldKind.paths }
        for field in fields.sorted(by: { $0.order < $1.order }) {
            guard let paths = config.paths[field.order] else { continue }
            let result = expandConfigurationPaths(paths, directoryBytes, base.count, diagnostics(config))
            if result != 0 { throw ParseFailure(name: result < 0 ? "OutOfMemory" : ConfigurationFile.openError(result)) }
        }
    }

    static func loadText(_ bytes: InputBytes, path: InputBytes, into value: OptionGeneration) throws {
        try parseText(bytes, fd: -1, path: path, into: value, palette: nil)
        let base = path.lastIndex(of: 47).map { InputBytes(rebasing: path.prefix(max(1, $0))) }
        try expandPaths(in: value, base: base)
    }

    static func parseText(_ bytes: InputBytes, fd: Int32, path: InputBytes, into value: OptionGeneration,
                          palette: UnsafePointer<ConfigPaletteTarget>?) throws {
        var failure: Error?
        let result = parseConfigurationInput(bytes, fd: fd, path: path, config: value, recordSource: palette == nil) { key, data, length, line in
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
            Logger(subsystem: "com.cjmvpu.mistty", category: "config")
                .warning("\(reason, privacy: .public) in \(String(validating: path, as: UTF8.self) ?? "<path>", privacy: .public)")
        }
    }

    /// Keep recovery and include diagnostics through theme and appearance replays.
    static func warn(_ bytes: [UInt8], on value: OptionGeneration, replay: Bool) throws {
        try bytes.withUnsafeBufferPointer {
            guard appendWarning(value, $0.baseAddress, $0.count) else { throw ParseFailure(name: "OutOfMemory") }
            if replay { value.replay.append(.warning, payload: $0) }
        }
    }

    static func loadIncludes(into value: OptionGeneration) throws {
        let descriptor = optionFields.first { $0.input.kind == ConfigFieldKind.paths }!
        let start = value.replay.entries.count
        defer { value.replay.finishIncludes(start: start) }
        var failure: Error?
        func consume(_ operation: () throws -> Void) -> Bool {
            do { try operation(); return true } catch { failure = error; return false }
        }
        do {
            try ConfigurationIncludes.load { index in
                guard let includes = value.paths[descriptor.order] else { return nil }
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

    static func applyModel(_ payload: SettingsPayload, path: InputBytes, to config: OptionGeneration) throws {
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
    static func applyRecord(_ bytes: InputBytes, path: InputBytes, to value: inout OptionGeneration) throws {
        let record: SettingsDocumentReader.Record
        do {
            record = try SettingsDocumentReader(json: SettingsJSON(bytes)).decode()
        } catch {
            throw ParseFailure(name: error.name)
        }
        func applyIfValid(_ input: SettingsPayload) throws -> Bool {
            func populate(_ destination: OptionGeneration) throws -> Bool {
                do { try applyModel(input, path: path, to: destination); return true } catch let error as ParseFailure {
                    if error.name == "OutOfMemory" { throw error }
                    return false
                }
            }
            // A rejected or partially written input must never mutate the caller's generation.
            let candidate = try openGeneration(dark: false)
            guard try populate(candidate) else { return false }
            for dark in [false, true] {
                var temporary = try openGeneration(dark: dark)
                guard try populate(temporary) else { return false }
                try finalizeGeneration(&temporary)
                if diagnostics(temporary).pointee.count != 0 { return false }
            }
            value = candidate
            return true
        }
        if try applyIfValid(SettingsPayload(record.current)) { return }
        if let previous = record.previous, try applyIfValid(SettingsPayload(previous)) {
            try warn(Array("Invalid settings; using the previous successful settings.".utf8), on: value, replay: true)
        } else {
            try warn(Array("Invalid settings; using built-in defaults. Open Settings to repair.".utf8), on: value, replay: true)
        }
    }
}
