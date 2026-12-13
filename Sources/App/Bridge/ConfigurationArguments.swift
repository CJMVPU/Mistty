import Darwin

nonisolated extension ConfigurationStorage {
    /// Process argv is borrowed. Journal entries and the direct child command
    /// each copy their bytes before the configuration generation is published.
    static func applyArguments(to value: inout OptionGeneration,
                               arguments: UnsafeBufferPointer<UnsafeMutablePointer<CChar>?> =
                                .init(start: CommandLine.unsafeArgv, count: Int(CommandLine.argc))) throws {
        let original = value
        let journal = original.replay
        let start = journal.entries.count
        let defaultFiles = fieldAddress("config-default-files", in: original).assumingMemoryBound(to: Bool.self)
        defaultFiles.pointee = true
        let families: [StaticString] = ["font-family", "font-family-bold", "font-family-italic", "font-family-bold-italic"]
        original.replaceFamilies = Set(families.map { descriptor($0).order })
        defer { original.replaceFamilies.removeAll() }

        guard let argv = arguments.baseAddress, !arguments.isEmpty else { return }
        var index = 1
        try consumeArguments(into: value, skipCommands: true) {
            guard index < arguments.count, let word = argv[index] else { return nil }
            defer { index += 1 }
            return (.init(start: UnsafeRawPointer(word).assumingMemoryBound(to: UInt8.self), count: strlen(word)), index)
        }
        if !defaultFiles.pointee, journal.entries.count > start {
            let replacement = try openGeneration(dark: original.dark)
            try restore(journal, from: start, dark: original.dark, into: replacement)
            value = replacement
        }
        try expandPaths(in: value, base: nil)
    }

    static func descriptor(_ key: StaticString) -> ConfigField {
        let bytes = InputBytes(start: key.utf8Start, count: key.utf8CodeUnitCount)
        return ConfigurationSchema.field(bytes, in: optionFields)!
    }

    static func fieldAddress(_ key: StaticString, in config: OptionGeneration) -> UnsafeMutableRawPointer {
        let offset = descriptor(key).input.offset
        return config.bytes + offset
    }

    static func restore(_ log: ConfigurationReplay, from start: Int, dark: Bool, into value: OptionGeneration) throws {
        try withReplayArguments(log, from: start, dark: dark, config: value) { next in
            try consumeArguments(into: value, skipCommands: false) { next().map { ($0, 0) } }
        }
    }

    private static func consumeArguments(into config: OptionGeneration, skipCommands: Bool,
                                         next: () -> (InputBytes, Int)?) throws {
        while let (argument, index) = next() {
            if skipCommands && argument.first == 43 { continue }
            if argument.elementsEqual("-e".utf8) {
                config.replay.append(.command, payload: .init(start: nil, count: 0))
                var tail: [LaunchArg] = []
                while let (word, _) = next() {
                    config.replay.append(.argument, payload: .init(start: word.baseAddress, count: word.count))
                    tail.append(.init(bytes: word.baseAddress, count: word.count))
                }
                guard !tail.isEmpty else {
                    try recordDiagnostic(on: config, key: .init(start: nil, count: 0),
                                         message: Array("missing command after -e".utf8), path: nil, line: index)
                    return
                }
                let slot = fieldAddress("initial-command", in: config).assumingMemoryBound(to: LaunchCommand.self)
                let stored = tail.withUnsafeBufferPointer {
                    slot.pointee.replace(with: .init(shell: nil, shell_len: 0, arguments: $0.baseAddress, count: $0.count))
                }
                guard stored else { throw ParseFailure(name: "OutOfMemory") }
                fieldAddress("quit-after-last-window-closed", in: config).assumingMemoryBound(to: Bool.self).pointee = true
                let shell: StaticString = "shell-integration"
                let name = InputBytes(start: shell.utf8Start, count: shell.utf8CodeUnitCount)
                let selected = ConfigurationSchema.atom(ConfigurationSchema.field(name, in: optionFields)!, in: config)
                if !InputBytes(start: selected.data, count: Int(selected.bits)).elementsEqual("none".utf8) {
                    let detect: StaticString = "detect"
                    try assignOption(key: name, value: .init(start: detect.utf8Start, count: detect.utf8CodeUnitCount),
                                     line: index, path: nil, into: config)
                }
                return
            }
            let raw = argument.baseAddress!
            config.replay.append(.argument, payload: .init(start: raw, count: argument.count))
            guard argument.starts(with: "--".utf8) else {
                try recordDiagnostic(on: config, key: argument, message: Array("invalid field".utf8), path: nil, line: index)
                continue
            }
            let equal = argument.dropFirst(2).firstIndex(of: 61)
            let option = equal.map { InputBytes(start: raw + $0 + 1, count: argument.count - $0 - 1) }
            let name = InputBytes(start: raw + 2, count: (equal ?? argument.endIndex) - 2)
            try assignOption(key: name, value: option, line: index, path: nil, into: config)
        }
    }
}
