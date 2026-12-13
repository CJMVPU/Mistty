import Darwin

nonisolated extension ConfigTheme {
    mutating func assign(_ input: UnsafeBufferPointer<UInt8>) -> OptionAssignment {
        if input.isEmpty {
            self = .init()
            return .success
        }
        var selection = ThemeSelection()
        do { try selection.read(input) } catch {
            switch error {
            case .valueRequired: return .valueRequired
            case .unclosedQuote: return .unclosedQuote
            case .unfinishedEscape: return .unfinishedEscape
            case .illegalEscape: return .illegalEscape
            case .invalid, .rejected: return .invalidValue
            }
        }
        light = selection.light
        dark = selection.dark
        return .success
    }

    var spelling: [UInt8]? {
        guard let day = light, let night = dark else { return [] }
        if day == night && ThemeSelection.single(day) { return day }
        let value = ThemeSelection.pair(day, night)
        return value.count <= 4096 ? value : nil
    }
}

nonisolated struct LaunchResolution {
    let source: ConfigurationLaunch.ShellSource
    let accountHome: Bool
    let expansionError: ConfigurationLaunch.ExpansionError?
}

nonisolated func resolveConfigurationLaunch(_ directory: inout ConfigDirectory,
                                            _ command: inout LaunchCommand, _ origin: ConfigurationLaunch.Origin,
                                            shell: [UInt8]?, home: [UInt8]?) -> LaunchResolution {
    var result = ConfigurationLaunch.resolve(directory.kind, path: directory.path,
        origin: origin, shell: { shell }, account: {
            SessionLogin.withCurrentRecord { (ConfigurationLaunch.bytes($0?.pw_shell), ConfigurationLaunch.bytes($0?.pw_dir)) }
        })
    var failure: ConfigurationLaunch.ExpansionError?
    if let original = result.path {
        do {
            if let expanded = try ConfigurationLaunch.expand(original, home: { ConfigurationLaunch.home(home) }, limit: Int(PATH_MAX)) {
                result.path = expanded
            }
        } catch { failure = error }
    }
    if let shell = result.shell { command = .shell(shell) }
    directory = .init(kind: result.directory, path: result.path)
    return .init(source: result.shellSource, accountHome: result.accountHome, expansionError: failure)
}
