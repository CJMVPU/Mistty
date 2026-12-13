import Darwin
import GhosttyKit

nonisolated extension ConfigurationStorage {
    /// Process argv is borrowed. Journal entries and the direct child command
    /// each copy their bytes before the configuration generation is published.
    static func applyArguments(to value: inout ghostty_config_t,
                               arguments: UnsafeBufferPointer<UnsafeMutablePointer<CChar>?> =
                                .init(start: CommandLine.unsafeArgv, count: Int(CommandLine.argc))) throws {
        let original = value
        let journal = journals(original).replay!
        let start = journal.pointee.map(countConfigurationReplay) ?? 0
        let defaultFiles = fieldAddress("config-default-files", in: original).assumingMemoryBound(to: Bool.self)
        defaultFiles.pointee = true
        let families: [StaticString] = ["font-family", "font-family-bold", "font-family-italic", "font-family-bold-italic"]
        let overwrite = families.map { fieldAddress($0, in: original).assumingMemoryBound(to: ghostty_config_strings_s.self) }
        for font in overwrite { font.pointee.overwrite_next = true }
        defer {
            for font in overwrite { font.pointee.overwrite_next = false }
            if original != value { disposeGeneration(original) }
        }

        guard let argv = arguments.baseAddress, !arguments.isEmpty else { return }
        var index = 1
        try consumeArguments(into: value, journal: journal, skipCommands: true) {
            guard index < arguments.count, let word = argv[index] else { return nil }
            defer { index += 1 }
            return (.init(start: UnsafeRawPointer(word).assumingMemoryBound(to: UInt8.self), count: strlen(word)), index)
        }
        if !defaultFiles.pointee, let log = journal.pointee, countConfigurationReplay(log) > start {
            let dark = original.load(fromByteOffset: NativeOptions.shared.layout.appearance, as: UInt8.self) != 0
            let replacement = try openGeneration(dark: dark)
            do { try restore(log, from: start, dark: dark, into: replacement) } catch {
                disposeGeneration(replacement)
                throw error
            }
            value = replacement
        }
        try expandPaths(in: value, base: nil)
    }

    static func fieldAddress(_ key: StaticString, in config: ghostty_config_t) -> UnsafeMutableRawPointer {
        let bytes = InputBytes(start: key.utf8Start, count: key.utf8CodeUnitCount)
        return config + ConfigurationSchema.field(bytes, in: optionFields)!.input.offset
    }

    static func restore(_ log: UnsafeMutableRawPointer, from start: Int, dark: Bool, into value: ghostty_config_t) throws {
        let owners = journals(value)
        try withReplayArguments(log, from: start, dark: dark, config: value) { next in
            try consumeArguments(into: value, journal: owners.replay, skipCommands: false) { next().map { ($0, 0) } }
        }
    }

    private static func consumeArguments(into config: ghostty_config_t, journal: UnsafeMutablePointer<UnsafeMutableRawPointer?>,
                                         skipCommands: Bool, next: () -> (InputBytes, Int)?) throws {
        while let (argument, index) = next() {
            if skipCommands && argument.first == 43 { continue }
            if argument.elementsEqual("-e".utf8) {
                journal.pointee = appendConfigurationReplay(journal.pointee, GHOSTTY_REPLAY_COMMAND, nil, 0)
                var tail: [ghostty_launch_arg_s] = []
                while let (word, _) = next() {
                    journal.pointee = appendConfigurationReplay(journal.pointee, GHOSTTY_REPLAY_ARGUMENT, word.baseAddress, word.count)
                    tail.append(.init(bytes: word.baseAddress, count: word.count))
                }
                guard !tail.isEmpty else {
                    try recordDiagnostic(on: config, key: .init(start: nil, count: 0),
                                         message: Array("missing command after -e".utf8), path: nil, line: index)
                    return
                }
                let slot = fieldAddress("initial-command", in: config).assumingMemoryBound(to: ghostty_launch_command_s.self)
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
            journal.pointee = appendConfigurationReplay(journal.pointee, GHOSTTY_REPLAY_ARGUMENT, raw, argument.count)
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
