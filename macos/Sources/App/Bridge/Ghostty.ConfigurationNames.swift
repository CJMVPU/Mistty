import Darwin
import GhosttyKit

nonisolated extension ghostty_launch_arg_s {
    var configBytes: UnsafeBufferPointer<UInt8> { .init(start: bytes, count: count) }

    static func owned(_ value: UnsafeBufferPointer<UInt8>) -> Self? {
        guard let pointer = malloc(value.count + 1)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        if let source = value.baseAddress { pointer.initialize(from: source, count: value.count) }
        pointer[value.count] = 0
        return .init(bytes: UnsafePointer(pointer), count: value.count)
    }

    func releaseBytes() { free(UnsafeMutableRawPointer(mutating: bytes)) }
}

nonisolated extension ghostty_config_directory_s {
    mutating func assign(_ input: UnsafeBufferPointer<UInt8>) -> Int32 {
        var next = Self()
        if !input.isEmpty {
            var offset = 0, count = 0
            let kind = configParseDirectory(input.baseAddress!, input.count, &offset, &count)
            guard kind >= 0 else { return 2 }
            next.tag = kind
            if kind == ConfigurationLaunch.Directory.path.rawValue {
                guard let path = ghostty_launch_arg_s.owned(.init(rebasing: input[offset..<(offset + count)])) else { return 7 }
                next.path = path
            }
        }
        path.releaseBytes()
        self = next
        return 0
    }

    var spelling: [UInt8] {
        switch ConfigurationLaunch.Directory(rawValue: tag) {
        case .path: Array(path.configBytes)
        case .home: Array("home".utf8)
        case .inherit: Array("inherit".utf8)
        default: []
        }
    }
}

nonisolated extension ghostty_config_theme_s {
    mutating func replace(light first: [UInt8], dark second: [UInt8]) -> Bool {
        guard let day = first.withUnsafeBufferPointer(ghostty_launch_arg_s.owned) else { return false }
        guard let night = second.withUnsafeBufferPointer(ghostty_launch_arg_s.owned) else { day.releaseBytes(); return false }
        light.releaseBytes()
        dark.releaseBytes()
        light = day
        dark = night
        return true
    }

    mutating func assign(_ input: UnsafeBufferPointer<UInt8>) -> Int32 {
        if input.isEmpty {
            light.releaseBytes()
            dark.releaseBytes()
            self = .init()
            return 0
        }
        var selection = ThemeSelection()
        do { try selection.read(input) } catch {
            switch error {
            case .valueRequired: return 2
            case .unclosedQuote: return 8
            case .unfinishedEscape: return 9
            case .illegalEscape: return 10
            case .invalid, .rejected: return 3
            }
        }
        return replace(light: selection.light!, dark: selection.dark!) ? 0 : 7
    }

    var spelling: [UInt8]? {
        guard light.bytes != nil else { return [] }
        let day = Array(light.configBytes), night = Array(dark.configBytes)
        if day == night && ThemeSelection.single(day) { return day }
        let value = ThemeSelection.pair(day, night)
        return value.count <= 4096 ? value : nil
    }
}

nonisolated func expandConfigurationTheme(_ slot: UnsafeMutablePointer<ghostty_config_theme_s>) -> Bool {
    let old = slot.pointee
    func expand(_ bytes: ghostty_launch_arg_s) -> [UInt8]? {
        try? ConfigurationLaunch.expand(Array(bytes.configBytes), home: { ConfigurationLaunch.home(ConfigurationLaunch.bytes(getenv("HOME"))) }, limit: Int(PATH_MAX))
    }
    let day = expand(old.light), night = expand(old.dark)
    guard day != nil || night != nil else { return true }
    return slot.pointee.replace(light: day ?? Array(old.light.configBytes), dark: night ?? Array(old.dark.configBytes))
}

nonisolated func resolveConfigurationLaunch(_ directory: UnsafeMutablePointer<ghostty_config_directory_s>,
                                            _ command: UnsafeMutablePointer<ghostty_launch_command_s>, _ origin: ConfigurationLaunch.Origin,
                                            shell: [UInt8]?, home: [UInt8]?) -> Int32 {
    let previous = directory.pointee
    guard let requested = ConfigurationLaunch.Directory(rawValue: previous.tag) else { return -1 }
    var result = ConfigurationLaunch.resolve(requested, path: requested == .path ? Array(previous.path.configBytes) : nil,
        origin: origin, shell: { shell }, account: {
            SessionLogin.withCurrentRecord { (ConfigurationLaunch.bytes($0?.pw_shell), ConfigurationLaunch.bytes($0?.pw_dir)) }
        })
    var status = result.shellSource.rawValue | (result.accountHome ? 8 : 0)
    if let original = result.path {
        do {
            if let expanded = try ConfigurationLaunch.expand(original, home: { ConfigurationLaunch.home(home) }, limit: Int(PATH_MAX)) {
                result.path = expanded
            }
        } catch { status |= error == .homeTooLong ? 16 : 32 }
    }
    let changed = result.directory != requested || (result.directory == .path && !(result.path ?? []).elementsEqual(previous.path.configBytes))
    var path = ghostty_launch_arg_s()
    if changed, let bytes = result.path {
        guard let new = bytes.withUnsafeBufferPointer(ghostty_launch_arg_s.owned) else { return -1 }
        path = new
    }
    if let shell = result.shell {
        let empty: StaticString = ""
        let stored = shell.withUnsafeBufferPointer { buffer in
            let start = UnsafeRawPointer(buffer.baseAddress ?? empty.utf8Start).assumingMemoryBound(to: CChar.self)
            return command.pointee.replace(with: .init(shell: start, shell_len: buffer.count, arguments: nil, count: 0))
        }
        if !stored { path.releaseBytes(); return -1 }
    }
    if changed {
        previous.path.releaseBytes()
        directory.pointee = .init(path: path, tag: result.directory.rawValue)
    }
    return Int32(status)
}
