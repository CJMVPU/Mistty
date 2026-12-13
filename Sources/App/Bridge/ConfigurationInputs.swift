import OSLog

/// Raw names preserve the diagnostics emitted by the CLI and saved settings.
nonisolated enum OptionAssignment: String {
    case success = "Success"
    case invalidField = "InvalidField"
    case valueRequired = "ValueRequired"
    case invalidValue = "InvalidValue"
    case invalidFormat = "InvalidFormat"
    case missingUnit = "MissingUnit"
    case tooManyArguments = "TooManyArguments"
    case unclosedQuote = "UnclosedQuote"
    case unfinishedEscape = "UnfinishedEscape"
    case illegalEscape = "IllegalEscape"
    case invalidString = "InvalidString"
    case utf8CannotEncodeSurrogateHalf = "Utf8CannotEncodeSurrogateHalf"
    case notImplemented = "NotImplemented"
    case overflow = "Overflow"
    case invalidAction = "InvalidAction"
}

nonisolated extension ConfigurationStorage {
    typealias InputBytes = UnsafeBufferPointer<UInt8>

    static func assignOption(key: InputBytes, value: InputBytes?, line: Int, path: InputBytes?, into config: OptionGeneration,
                             isTheme: Bool = false) {
        if key.elementsEqual(RetiredSetting.cursorMode.utf8) { return }
        let status = ConfigurationSchema.assign(key: key, value: value, isTheme: isTheme, config: config)
        guard status != .success else { return }
        var message: [UInt8]
        switch status {
        case .invalidField: message = Array("unknown field".utf8)
        case .valueRequired, .invalidValue:
            if status == .valueRequired {
                message = Array("value required".utf8)
            } else {
                message = Array("invalid value \"".utf8)
                if let value { message.append(contentsOf: value) } else { message.append(contentsOf: "null".utf8) }
                message.append(34)
            }
            if let field = ConfigurationSchema.field(key), field.input.suggest_choices {
                message.append(contentsOf: ", valid values are: ".utf8)
                for (index, name) in field.input.choices.enumerated() {
                    if index > 0 { message.append(contentsOf: ", ".utf8) }
                    message.append(contentsOf: name)
                }
            }
        default: message = Array(("unknown error error." + status.rawValue).utf8)
        }
        recordDiagnostic(on: config, key: key, message: message, path: path, line: line)
    }

    static func recordDiagnostic(on config: OptionGeneration, key: InputBytes, message: [UInt8], path: InputBytes?, line: Int) {
        var item = ConfigurationDiagnostic(key: Array(key), message: message)
        if let path, !path.isEmpty {
            item.origin = .file(Array(path))
        } else if path == nil && line > 0 {
            item.origin = .commandLine
        }
        item.line = line
        config.diagnostics.append(item)
    }

    static func expandPaths(in config: OptionGeneration, base: InputBytes?) throws {
        guard let base else {
            guard let cwd = getcwd(nil, 0) else { throw ParseFailure(name: ConfigurationFile.openError(errno)) }
            defer { free(cwd) }
            return try expandPaths(in: config, base: .init(start: UnsafeRawPointer(cwd).assumingMemoryBound(to: UInt8.self), count: strlen(cwd)))
        }
        config.replay.append(.directory, payload: base)
        for field in NativeOptions.shared.paths {
            let result = config.paths[field.order]?.expand(base) { bytes in
                config.diagnostics.append(.init(message: bytes))
            }
            if let result, result != 0 { throw ParseFailure(name: ConfigurationFile.openError(result)) }
        }
    }

    static func loadText(_ bytes: InputBytes, path: InputBytes, into value: OptionGeneration) throws {
        try parseText(bytes, fd: -1, path: path, into: value, isTheme: false)
        let base = path.lastIndex(of: 47).map { InputBytes(rebasing: path.prefix(max(1, $0))) }
        try expandPaths(in: value, base: base)
    }

    static func parseText(_ bytes: InputBytes, fd: Int32, path: InputBytes, into value: OptionGeneration,
                          isTheme: Bool) throws {
        if !isTheme {
            if value.sources == nil { value.sources = ConfigurationSources() }
            value.sources?.append(path: path, bytes: bytes)
        }
        let result = ConfigurationText.parse(bytes: bytes, fd: fd) { argument, line, equal in
            let key = InputBytes(rebasing: argument[2..<(equal ?? argument.count)])
            if !isTheme || !key.elementsEqual("palette".utf8) {
                value.replay.append(.argument, payload: argument)
            }
            let option = equal.map { InputBytes(rebasing: argument[($0 + 1)...]) }
            assignOption(key: key, value: option, line: line, path: path, into: value, isTheme: isTheme)
            return true
        }
        switch result {
        case .complete: break
        case .assignmentFailed: throw ParseFailure(name: "InvalidSettingsSource")
        case .tooLong, .readFailed:
            let reason = result == .tooLong ? "configuration line too long" : "cannot read configuration file"
            Logger(subsystem: "com.cjmvpu.mistty", category: "config")
                .warning("\(reason, privacy: .public) in \(String(validating: path, as: UTF8.self) ?? "<path>", privacy: .public)")
        }
    }

    /// Keep recovery and include diagnostics through theme and appearance replays.
    static func warn(_ bytes: [UInt8], on value: OptionGeneration, replay: Bool) {
        value.diagnostics.append(.init(message: bytes))
        if replay { bytes.withUnsafeBufferPointer { value.replay.append(.warning, payload: $0) } }
    }

    static func loadIncludes(into value: OptionGeneration) throws {
        let descriptor = NativeOptions.shared.paths.first { $0.input.kind == ConfigFieldKind.paths }!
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
                return .init(path: entry.bytes, optional: entry.optional)
            } visit: { entry, bytes in
                consume { try entry.path.withUnsafeBufferPointer { try loadText(bytes, path: $0, into: value) } }
            } report: { message in warn(message, on: value, replay: true); return true }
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
                case .userKey: return ConfigurationSchema.field(key) == nil ? 1 : 0
                case .scalar:
                    if let error = ConfigurationSchema.scalarError(key, raw: value) {
                        warn(Array(key) + ": ".utf8 + error.name.utf8, on: config, replay: false)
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
            let candidate = openGeneration(dark: false)
            guard try populate(candidate) else { return false }
            for dark in [false, true] {
                var temporary = openGeneration(dark: dark)
                guard try populate(temporary) else { return false }
                try finalizeGeneration(&temporary)
                if !temporary.diagnostics.isEmpty { return false }
            }
            value = candidate
            return true
        }
        if try applyIfValid(SettingsPayload(record.current)) { return }
        if let previous = record.previous, try applyIfValid(SettingsPayload(previous)) {
            warn(Array("Invalid settings; using the previous successful settings.".utf8), on: value, replay: true)
        } else {
            warn(Array("Invalid settings; using built-in defaults. Open Settings to repair.".utf8), on: value, replay: true)
        }
    }
}
