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
        original["config-default-files"] = 1
        let families: [String] = ["font-family", "font-family-bold", "font-family-italic", "font-family-bold-italic"]
        original.replaceFamilies = Set(families.map { descriptor($0).order })
        defer { original.replaceFamilies.removeAll() }

        guard let argv = arguments.baseAddress, !arguments.isEmpty else { return }
        var index = 1
        consumeArguments(into: value, skipCommands: true) {
            guard index < arguments.count, let word = argv[index] else { return nil }
            defer { index += 1 }
            return (.init(start: UnsafeRawPointer(word).assumingMemoryBound(to: UInt8.self), count: strlen(word)), index)
        }
        if original["config-default-files"] == 0, journal.entries.count > start {
            let replacement = openGeneration(dark: original.dark)
            restore(journal, from: start, dark: original.dark, into: replacement)
            value = replacement
        }
        try expandPaths(in: value, base: nil)
    }

    static func descriptor(_ key: String) -> ConfigField {
        NativeOptions.shared.byName[key]!
    }

    static func restore(_ log: ConfigurationReplay, from start: Int, dark: Bool, into value: OptionGeneration) {
        withReplayArguments(log, from: start, dark: dark, config: value) { next in
            consumeArguments(into: value, skipCommands: false) { next().map { ($0, 0) } }
        }
    }

    private static func consumeArguments(into config: OptionGeneration, skipCommands: Bool,
                                         next: () -> (InputBytes, Int)?) {
        while let (argument, index) = next() {
            if skipCommands && argument.first == 43 { continue }
            if argument.elementsEqual("-e".utf8) {
                config.replay.append(.command, payload: .init(start: nil, count: 0))
                var tail = [[UInt8]]()
                while let (word, _) = next() {
                    config.replay.append(.argument, payload: word)
                    tail.append(Array(word))
                }
                guard !tail.isEmpty else {
                    recordDiagnostic(on: config, key: .init(start: nil, count: 0),
                                         message: Array("missing command after -e".utf8), path: nil, line: index)
                    return
                }
                config.initialCommand = .direct(tail)
                config["quit-after-last-window-closed"] = 1
                let shell: StaticString = "shell-integration"
                let name = InputBytes(start: shell.utf8Start, count: shell.utf8CodeUnitCount)
                let selected = ConfigurationSchema.atom(ConfigurationSchema.field(name)!, in: config)
                if !selected.data.elementsEqual("none".utf8) {
                    let detect: StaticString = "detect"
                    assignOption(key: name, value: .init(start: detect.utf8Start, count: detect.utf8CodeUnitCount),
                                     line: index, path: nil, into: config)
                }
                return
            }
            config.replay.append(.argument, payload: argument)
            guard argument.starts(with: "--".utf8) else {
                recordDiagnostic(on: config, key: argument, message: Array("invalid field".utf8), path: nil, line: index)
                continue
            }
            let equal = argument.dropFirst(2).firstIndex(of: 61)
            let option = equal.map { InputBytes(rebasing: argument[($0 + 1)...]) }
            let name = InputBytes(rebasing: argument[2..<(equal ?? argument.endIndex)])
            assignOption(key: name, value: option, line: index, path: nil, into: config)
        }
    }
}
