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
        let reader = ConfigurationDisplay(config: value, fields: optionFields)
        func slot<T>(_ name: StaticString, _ type: T.Type) -> UnsafeMutablePointer<T> {
            fieldAddress(name, in: value).assumingMemoryBound(to: type)
        }
        if reader.bits("term") == 0 {
            let key: StaticString = "term", term: StaticString = "xterm-mistty"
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

        if let regular = value.strings[descriptor("font-family").order] {
            for name: StaticString in ["font-family-bold", "font-family-italic", "font-family-bold-italic"] {
                let index = descriptor(name).order
                if value.strings[index] == nil { value.strings[index] = regular }
            }
        }
        func clamp(_ value: inout Double, _ lower: Double, _ upper: Double) {
            value = fmin(upper, fmax(lower, value))
        }
        let multiplier = slot("mouse-scroll-multiplier", ScrollMultiplier.self)
        clamp(&multiplier.pointee.precision, 0.01, 10_000)
        clamp(&multiplier.pointee.discrete, 0.01, 10_000)
        clamp(&slot("unfocused-split-opacity", Double.self).pointee, 0.15, 1)
        clamp(&slot("minimum-contrast", Double.self).pointee, 1, 21)
        clamp(&slot("faint-opacity", Double.self).pointee, 0, 1)
        for (key, minSize): (StaticString, UInt32) in [("window-width", 10), ("window-height", 4)] {
            let size = slot(key, UInt32.self)
            if size.pointee > 0 { size.pointee = max(minSize, size.pointee) }
        }
        let interval = slot("click-repeat-interval", UInt32.self)
        if interval.pointee == 0 { interval.pointee = UInt32(ceil(NSEvent.doubleClickInterval * 1000)) }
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

    private static func resolveTheme(_ value: inout OptionGeneration) throws {
        let slot = fieldAddress("theme", in: value).assumingMemoryBound(to: ConfigTheme.self)
        guard slot.pointee.light.bytes != nil else { return }
        guard expandConfigurationTheme(slot) else { throw ParseFailure(name: "OutOfMemory") }
        let light = Array(slot.pointee.light.configBytes), dark = Array(slot.pointee.dark.configBytes)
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
            value.themeDependent = true
        }
    }

    /// Assemble the theme first, then replay the user's settings. Publish the
    /// replacement only after every step that can fail has succeeded.
    private static func applyTheme(fd: Int32, path: InputBytes, dark: Bool, into value: inout OptionGeneration) throws {
        let replacement = try openGeneration(dark: dark)
        let layout = NativeOptions.shared.layout
        var palette = ConfigPaletteTarget(colors: (replacement.bytes + layout.palette_value).assumingMemoryBound(to: UInt32.self),
                                                       defaults: NativeOptions.shared.catalog.default_palette,
                                                       mask: (replacement.bytes + layout.palette_mask).assumingMemoryBound(to: UInt64.self))
        try parseText(.init(start: nil, count: 0), fd: fd, path: path, into: replacement, palette: &palette)
        replacement.replay.sealTheme(dark: dark, palette: UnsafeBufferPointer(replacement.palette))
        try restore(value.replay, from: 0, dark: dark, into: replacement)
        replacement.copySources(from: value)
        value = replacement
    }
}
