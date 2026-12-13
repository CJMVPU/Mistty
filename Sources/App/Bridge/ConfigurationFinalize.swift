import AppKit
import OSLog

nonisolated extension ConfigurationStorage {
    #if DEBUG
    static let configurationBundleIdentifier = "com.cjmvpu.mistty.debug"
    #else
    static let configurationBundleIdentifier = "com.cjmvpu.mistty"
    #endif

    /// Match the process environment captured when the first generation opens.
    /// Keep raw bytes for shells and home directories with non-UTF-8 names.
    struct LaunchEnvironment {
        var origin: ConfigurationLaunch.Origin = [.lookup]
        let shell = ConfigurationLaunch.bytes(getenv("SHELL"))
        let home = ConfigurationLaunch.bytes(getenv("HOME"))
        init() {
            if getppid() == 1 || ConfigurationLaunch.bytes(getenv("MISTTY_MAC_LAUNCH_SOURCE")) == Array("app".utf8) { origin.insert(.desktop) }
            if let program = getenv("TERM_PROGRAM"), program.pointee != 0 { origin.insert(.terminal) }
            if CommandLine.argc > 1 { origin.insert(.arguments) }
        }
    }
    static let launchEnvironment = LaunchEnvironment()

    static func finalizeGeneration(_ value: inout OptionGeneration) throws {
        try resolveTheme(&value)
        let reader = ConfigurationDisplay(config: value)
        if reader.atom("term").data.isEmpty {
            let key: StaticString = "term", term: StaticString = "xterm-mistty"
            assignOption(key: .init(start: key.utf8Start, count: key.utf8CodeUnitCount),
                             value: .init(start: term.utf8Start, count: term.utf8CodeUnitCount), line: 0, path: nil, into: value)
        }
        let env = launchEnvironment
        var origin = env.origin
        if value.command != .unset { origin.insert(.hasCommand) }
        let status = resolveConfigurationLaunch(&value.directory, &value.command, origin, shell: env.shell, home: env.home)
        logLaunch(status, command: value.command, directory: value.directory)
        if reader.bits("link-url") == 0 { value.links = false }
        value.remaps.order()

        if let regular = value.strings[descriptor("font-family").order] {
            for name: String in ["font-family-bold", "font-family-italic", "font-family-bold-italic"] {
                let index = descriptor(name).order
                if value.strings[index] == nil { value.strings[index] = regular }
            }
        }
        func clamp(_ value: inout Double, _ lower: Double, _ upper: Double) {
            value = fmin(upper, fmax(lower, value))
        }
        clamp(&value.scrollMultiplier.precision, 0.01, 10_000)
        clamp(&value.scrollMultiplier.discrete, 0.01, 10_000)
        for (key, lower, upper): (String, Double, Double) in [
            ("unfocused-split-opacity", 0.15, 1), ("minimum-contrast", 1, 21), ("faint-opacity", 0, 1),
        ] {
            var number = Double(bitPattern: value[key])
            clamp(&number, lower, upper)
            value[key] = number.bitPattern
        }
        for (key, minSize): (String, UInt64) in [("window-width", 10), ("window-height", 4)] where value[key] > 0 {
            value[key] = max(minSize, value[key])
        }
        if value["click-repeat-interval"] == 0 { value["click-repeat-interval"] = UInt64(ceil(NSEvent.doubleClickInterval * 1000)) }
    }

    private static func logLaunch(_ status: LaunchResolution, command: LaunchCommand, directory: ConfigDirectory) {
        let log = Logger(subsystem: "com.cjmvpu.mistty", category: "config")
        let shell = status.source
        switch shell {
        case .configured: log.info("shell src=config")
        case .environment, .account:
            guard case let .shell(bytes) = command else { break }
            let name = String(validating: bytes, as: UTF8.self) ?? "<shell>"
            let source = shell == .account ? "account" : "environment"
            log.info("default shell source=\(source, privacy: .public) value=\(name, privacy: .public)")
        case .missing: log.warning("no default shell found, will default to using sh")
        default: break
        }
        guard status.accountHome || status.expansionError != nil else { return }
        let path = String(validating: directory.path ?? [], as: UTF8.self) ?? "<path>"
        if status.accountHome { log.info("default working directory src=passwd value=\(path, privacy: .public)") }
        if let failure = status.expansionError {
            let reason = failure == .homeTooLong ? "HomeDetectionFailed" : "BufferTooSmall"
            log.warning("failed to expand home directory in path \"\(path, privacy: .public)\": error.\(reason, privacy: .public)")
        }
    }

    private static func resolveTheme(_ value: inout OptionGeneration) throws {
        guard let day = value.theme.light, let night = value.theme.dark else { return }
        func expand(_ bytes: [UInt8]) -> [UInt8] {
            (try? ConfigurationLaunch.expand(bytes, home: { ConfigurationLaunch.home(ConfigurationLaunch.bytes(getenv("HOME"))) },
                                             limit: Int(PATH_MAX))) ?? bytes
        }
        let light = expand(day), dark = expand(night)
        value.theme = .init(light: light, dark: dark)
        let appearance = value.dark
        var failure: Error?
        let success = ConfigurationTheme.load(appearance ? dark : light, directory: {
            $0.path.bytes(bundleIdentifier: configurationBundleIdentifier)
        }, visit: { path, fd in
            do {
                try path.withUnsafeBufferPointer { try applyTheme(fd: fd, path: $0, dark: appearance, into: &value) }
                return true
            } catch { failure = error; return false }
        }, report: { message in
            warn(message, on: value, replay: false)
            return true
        })
        guard success else { throw failure ?? ParseFailure(name: "Unexpected") }
        if light != dark {
            let reader = ConfigurationDisplay(config: value)
            let theme = reader.atom("window-theme")
            if theme.data.elementsEqual("auto".utf8) {
                let key: StaticString = "window-theme", system: StaticString = "system"
                assignOption(key: .init(start: key.utf8Start, count: key.utf8CodeUnitCount),
                                 value: .init(start: system.utf8Start, count: system.utf8CodeUnitCount), line: 0, path: nil, into: value)
            }
            value.themeDependent = true
        }
    }

    /// Assemble the theme first, then replay the user's settings. Publish the
    /// replacement only after every step that can fail has succeeded.
    private static func applyTheme(fd: Int32, path: InputBytes, dark: Bool, into value: inout OptionGeneration) throws {
        let replacement = openGeneration(dark: dark)
        try parseText(.init(start: nil, count: 0), fd: fd, path: path, into: replacement, isTheme: true)
        replacement.replay.sealTheme(dark: dark, palette: replacement.palette)
        restore(value.replay, from: 0, dark: dark, into: replacement)
        replacement.copySources(from: value)
        value = replacement
    }
}
