import Cocoa
import System

extension TerminalRuntime {
    struct SessionLaunch {
        let settings: SessionIOConfiguration
        var grid = SessionGridDefaults()
        var policy = SessionPolicy()
        var directory: [UInt8]?
        var waitAfterCommand = false
    }

    /// Surface overrides inherit unset values from the app configuration.
    struct SurfaceConfiguration {
        /// Explicit font size to use in points
        var fontSize: Float32?

        /// Explicit working directory. This is normalized on assignment to
        /// remove any redundant and trailing path separators.
        var workingDirectory: String? {
            get { normalizedWorkingDirectory }
            set { normalizedWorkingDirectory = newValue.map { FilePath($0).string } }
        }
        private var normalizedWorkingDirectory: String?

        /// Explicit command to set
        var command: String?

        /// Environment variables to set for the terminal
        var environmentVariables: [String: String] = [:]

        /// Extra input to send as stdin
        var initialInput: String?

        /// Wait after the command
        var waitAfterCommand: Bool = false

        /// Context for surface creation
        var context: SurfaceContext = SurfaceContext.window

        init() {}

        nonisolated struct Inheritance: Sendable {
            let font: Bool
            let window: Bool
            let tab: Bool
            let split: Bool

            func includesDirectory(_ context: SurfaceContext) -> Bool {
                switch context {
                case SurfaceContext.window: window
                case SurfaceContext.tab: tab
                case SurfaceContext.split: split
                default: false
                }
            }
        }

        /// Own the current directory before releasing the terminal lock.
        init(inheriting surface: Surface, context: SurfaceContext, policy: Inheritance) {
            self.context = context
            self.fontSize = 0
            let directory = policy.includesDirectory(context)
            guard policy.font || directory else { return }
            if policy.font { fontSize = surface.callbackContext.status.pointee.layout.font.points }
            if directory {
                surface.callbackContext.withGrid { grid in
                    let path = grid.buffers.pointee.directory
                    if path.length > 0, let bytes = path.bytes {
                        workingDirectory = String(validatingCString: UnsafeRawPointer(bytes).assumingMemoryBound(to: CChar.self))
                    }
                    return false
                }
            }
        }

        /// Copy bytes before the conditioned configuration generation can be released.
        /// Paths are opened on the I/O queue immediately before the child starts.
        private func makeIOWorker(defaults: SessionDefaults, command: SessionCommand) -> SessionWorker? {
            guard initialInput != nil || !defaults.inputs.isEmpty else { return SessionWorker(command: command) }
            let input = SessionInput()
            if let initialInput {
                guard initialInput.withCString({ literal in
                    input.append(.init(start: literal, count: strlen(literal)), isPath: false)
                }) else { return nil }
            } else {
                for entry in defaults.inputs {
                    guard entry.bytes.withUnsafeBytes({ input.append($0, isPath: entry.path) }) else { return nil }
                }
            }
            return SessionWorker(command: command, input: input)
        }

        /// Keep direct argv and shell expressions distinct through session startup.
        func withLaunch<T>(initialSession: Bool, dark: Bool, defaults: SessionDefaults, id: UInt64,
                           _ body: (inout SessionLaunch, SessionWorker, LaunchCommand) -> T?) -> T? {
            var launch = SessionLaunch(settings: SessionIOConfiguration(defaults, dark: dark))
            launch.grid = defaults.grid
            launch.policy = defaults.policy
            let firstCommand = initialSession && defaults.initial_command != .unset
            // AppleScript and other explicit commands use shell mode and keep the terminal open.
            let shell = (command?.utf8.first ?? 0) == 0 ? nil : command
            var selected = firstCommand ? defaults.initial_command : defaults.command
            launch.waitAfterCommand = waitAfterCommand || shell != nil || defaults.wait_after_command
            launch.directory = defaults.directory
            if let workingDirectory, FilePath(workingDirectory).isAbsolute {
                let fd = Darwin.open(workingDirectory, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
                if fd >= 0 {
                    Darwin.close(fd)
                    launch.directory = Array(workingDirectory.utf8.prefix { $0 != 0 })
                }
            }
            if !firstCommand, let shell { selected = .shell(Array(shell.utf8.prefix { $0 != 0 })) }
            guard let plan = makeCommand(selected, launch: launch, defaults: defaults, id: id),
                  let io = makeIOWorker(defaults: defaults, command: plan) else { return nil }
            return body(&launch, io, selected)
        }

        private func makeCommand(_ command: LaunchCommand, launch: SessionLaunch,
                                 defaults: SessionDefaults, id: UInt64) -> SessionCommand? {
            var request = SessionCommandConfig()
            request.surfaceID = id
            request.processEnvironment = UnsafeRawPointer(environ).assumingMemoryBound(to: Optional<UnsafePointer<CChar>>.self)
            request.terminal = defaults.term
            request.shell = defaults.shell_integration
            request.features = defaults.shell_features
            request.blink = defaults.cursor_blink
            request.cwd = launch.directory
            request.command = command
            request.resources = AppResources.pathBytes.map { Array($0) }
            request.binary = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent()
                .withUnsafeFileSystemRepresentation { ConfigurationLaunch.bytes($0) }
            request.version = Array(NativeBuild.version.utf8)
            request.overrides = defaults.environment
            request.surfaceEnvironment = environmentVariables
            return try? SessionCommand(request)
        }
    }
}

nonisolated extension SessionPolicy {
    func mappedModifiers(_ mods: UInt16) -> UInt16 {
        mappedKeyModifiers(remaps, mods)
    }
}
