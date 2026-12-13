import Darwin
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
            if getppid() == 1 || ConfigurationLaunch.bytes(getenv("MISTTY_MAC_LAUNCH_SOURCE") ?? getenv("CGHOSTTY_MAC_LAUNCH_SOURCE")) == Array("app".utf8) { origin.insert(.desktop) }
            if let program = getenv("TERM_PROGRAM"), program.pointee != 0 { origin.insert(.terminal) }
            if CommandLine.argc > 1 { origin.insert(.arguments) }
        }
    }
    static let launchEnvironment = LaunchEnvironment()

    static func finalizeGeneration(_ value: inout UnsafeMutableRawPointer) throws {
        try resolveTheme(&value)
        let reader = ConfigurationDisplay(config: value, fields: optionFields)
        func slot<T>(_ name: StaticString, _ type: T.Type) -> UnsafeMutablePointer<T> {
            fieldAddress(name, in: value).assumingMemoryBound(to: type)
        }
        if reader.bits("term") == 0 {
            let key: StaticString = "term", term: StaticString = "xterm-ghostty"
            try assignOption(key: .init(start: key.utf8Start, count: key.utf8CodeUnitCount),
                             value: .init(start: term.utf8Start, count: term.utf8CodeUnitCount), line: 0, path: nil, into: value)
        }
        let command = slot("command", LaunchCommand.self)
        let directory = slot("working-directory", ConfigDirectory.self)
        let env = launchEnvironment
        var origin = env.origin
        if command.pointee.shell != nil || command.pointee.arguments != nil { origin.insert(.hasCommand) }
        let status = resolveConfigurationLaunch(directory, command, origin, shell: env.shell, home: env.home)
        guard status >= 0 else { throw ParseFailure(name: "OutOfMemory") }
        logLaunch(status, command: command.pointee, directory: directory.pointee)
        if reader.bits("link-url") == 0 { slot("link", Bool.self).pointee = false }
        slot("key-remap", ConfigKeyRemaps.self).pointee.order()

        var effective = OptionEffectiveValues()
        typealias Families = ConfigStrings
        effective.families = [slot("font-family", Families.self), slot("font-family-bold", Families.self),
                              slot("font-family-italic", Families.self), slot("font-family-bold-italic", Families.self)]
        let multiplier = slot("mouse-scroll-multiplier", ScrollMultiplier.self)
        let precision = MemoryLayout<ScrollMultiplier>.offset(of: \.precision)!
        let discrete = MemoryLayout<ScrollMultiplier>.offset(of: \.discrete)!
        effective.scroll_precision = (UnsafeMutableRawPointer(multiplier) + precision).assumingMemoryBound(to: Double.self)
        effective.scroll_discrete = (UnsafeMutableRawPointer(multiplier) + discrete).assumingMemoryBound(to: Double.self)
        effective.split_opacity = slot("unfocused-split-opacity", Double.self)
        effective.contrast = slot("minimum-contrast", Double.self)
        effective.faint_opacity = slot("faint-opacity", Double.self)
        effective.window_width = slot("window-width", UInt32.self)
        effective.window_height = slot("window-height", UInt32.self)
        effective.click_interval = slot("click-repeat-interval", UInt32.self)
        finalizeEffectiveConfiguration(&effective)
    }

    private static func logLaunch(_ status: Int32, command: LaunchCommand, directory: ConfigDirectory) {
        let log = Logger(subsystem: "com.cjmvpu.mistty", category: "config")
        let shell = ConfigurationLaunch.ShellSource(rawValue: UInt8(status & 7))
        switch shell {
        case .configured: log.info("shell src=config")
        case .environment, .account:
            let name = String(validating: UnsafeRawBufferPointer(start: command.shell, count: command.shell_len), as: UTF8.self) ?? "<shell>"
            let source = shell == .account ? "account" : "environment"
            log.info("default shell source=\(source, privacy: .public) value=\(name, privacy: .public)")
        case .missing: log.warning("no default shell found, will default to using sh")
        default: break
        }
        guard status & 56 != 0 else { return }
        let path = String(validating: directory.path.configBytes, as: UTF8.self) ?? "<path>"
        if status & 8 != 0 { log.info("default working directory src=passwd value=\(path, privacy: .public)") }
        if status & 48 != 0 {
            let reason = status & 16 != 0 ? "HomeDetectionFailed" : "BufferTooSmall"
            log.warning("failed to expand home directory in path \"\(path, privacy: .public)\": error.\(reason, privacy: .public)")
        }
    }

    private static func resolveTheme(_ value: inout UnsafeMutableRawPointer) throws {
        let slot = fieldAddress("theme", in: value).assumingMemoryBound(to: ConfigTheme.self)
        guard slot.pointee.light.bytes != nil else { return }
        guard expandConfigurationTheme(slot) else { throw ParseFailure(name: "OutOfMemory") }
        let light = Array(slot.pointee.light.configBytes), dark = Array(slot.pointee.dark.configBytes)
        let appearance = (value + NativeOptions.shared.layout.appearance).load(as: UInt8.self) != 0
        var failure: Error?
        let success = ConfigurationTheme.load(appearance ? dark : light, directory: {
            $0.path.bytes(bundleIdentifier: configurationBundleIdentifier)
        }, visit: { path, fd in
            do {
                try path.withUnsafeBufferPointer { try applyTheme(fd: fd, path: $0, dark: appearance, into: &value) }
                return true
            } catch { failure = error; return false }
        }, report: { message in
            do { try warn(message, on: value, replay: false); return true } catch { failure = error; return false }
        })
        guard success else { throw failure ?? ParseFailure(name: "Unexpected") }
        if light != dark {
            let reader = ConfigurationDisplay(config: value, fields: optionFields)
            let theme = reader.atom("window-theme")
            if InputBytes(start: theme.data, count: Int(theme.bits)).elementsEqual("auto".utf8) {
                let key: StaticString = "window-theme", system: StaticString = "system"
                try assignOption(key: .init(start: key.utf8Start, count: key.utf8CodeUnitCount),
                                 value: .init(start: system.utf8Start, count: system.utf8CodeUnitCount), line: 0, path: nil, into: value)
            }
            (value + NativeOptions.shared.layout.theme_dependent).storeBytes(of: true, as: Bool.self)
        }
    }

    /// Assemble the theme first, then replay the user's settings. Publish the
    /// replacement only after every step that can fail has succeeded.
    private static func applyTheme(fd: Int32, path: InputBytes, dark: Bool, into value: inout UnsafeMutableRawPointer) throws {
        var replacement = try openGeneration(dark: dark)
        defer { disposeGeneration(replacement) }
        let layout = NativeOptions.shared.layout
        var palette = ConfigPaletteTarget(colors: (replacement + layout.palette_value).assumingMemoryBound(to: UInt32.self),
                                                       defaults: NativeOptions.shared.catalog.default_palette,
                                                       mask: (replacement + layout.palette_mask).assumingMemoryBound(to: UInt64.self))
        try parseText(.init(start: nil, count: 0), fd: fd, path: path, into: replacement, palette: &palette)
        let destination = journals(replacement), original = journals(value)
        destination.replay.pointee = sealConfigurationTheme(destination.replay.pointee, dark, destination.palette, destination.palette_len)
        if let log = original.replay.pointee { try restore(log, from: 0, dark: dark, into: replacement) }
        if let sources = original.sources.pointee { destination.sources.pointee = configSourcesCopy(sources, destination.sources.pointee) }
        swap(&replacement, &value)
    }
}
