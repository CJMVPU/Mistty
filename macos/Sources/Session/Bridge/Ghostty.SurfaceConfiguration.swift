import Cocoa
import GhosttyKit
import System

extension Ghostty {
    struct SessionLaunch {
        let settings: SessionIOConfiguration
        var grid = ghostty_terminal_grid_defaults_s()
        var policy = ghostty_session_policy_s()
        var directory: UnsafePointer<UInt8>?
        var directoryLength = 0
        var waitAfterCommand = false
    }

    /// The configuration for a surface. For any configuration not set, defaults will be chosen from
    /// libghostty, usually from the Ghostty configuration.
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
        var context: ghostty_surface_context_e = GHOSTTY_SURFACE_CONTEXT_WINDOW

        init() {}

        nonisolated struct Inheritance: Sendable {
            let font: Bool
            let window: Bool
            let tab: Bool
            let split: Bool

            func includesDirectory(_ context: ghostty_surface_context_e) -> Bool {
                switch context {
                case GHOSTTY_SURFACE_CONTEXT_WINDOW: window
                case GHOSTTY_SURFACE_CONTEXT_TAB: tab
                case GHOSTTY_SURFACE_CONTEXT_SPLIT: split
                default: false
                }
            }
        }

        /// Own the current directory before releasing the terminal lock.
        init(inheriting surface: Surface, context: ghostty_surface_context_e, policy: Inheritance) {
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
        private func makeIOWorker(defaults: ghostty_session_defaults_s, command: SessionCommand) -> SessionWorker? {
            guard initialInput != nil || defaults.input_count > 0 else { return SessionWorker(command: command) }
            let input = SessionInput()
            if let initialInput {
                guard initialInput.withCString({ literal in
                    input.append(.init(start: literal, count: strlen(literal)), isPath: false)
                }) else { return nil }
            } else {
                for entry in UnsafeBufferPointer(start: defaults.inputs, count: defaults.input_count) {
                    guard input.append(.init(start: entry.bytes, count: entry.count), isPath: entry.path) else { return nil }
                }
            }
            return SessionWorker(command: command, input: input)
        }

        /// Provides a C-compatible ghostty configuration within a closure. The configuration
        /// and all its string pointers are only valid within the closure.
        func withLaunch<T>(initialSession: Bool, dark: Bool, defaults: ghostty_session_defaults_s, id: UInt64,
                           _ body: (inout SessionLaunch, SessionWorker, ghostty_launch_command_s) -> T?) -> T? {
            var launch = SessionLaunch(settings: SessionIOConfiguration(defaults, dark: dark))
            launch.grid = defaults.grid
            launch.policy = defaults.policy
            let firstCommand = initialSession && (defaults.initial_command.arguments != nil || defaults.initial_command.shell != nil)
            // AppleScript and other explicit commands use shell mode and keep the terminal open.
            let shell = (command?.utf8.first ?? 0) == 0 ? nil : command
            var selected = firstCommand ? defaults.initial_command : defaults.command
            launch.waitAfterCommand = waitAfterCommand || shell != nil || defaults.wait_after_command
            launch.directory = defaults.directory
            launch.directoryLength = defaults.directory_len
            return workingDirectory.withCString { directory in
                if let directory, let workingDirectory, FilePath(workingDirectory).isAbsolute {
                    let fd = Darwin.open(directory, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
                    if fd >= 0 {
                        Darwin.close(fd)
                        launch.directory = UnsafeRawPointer(directory).assumingMemoryBound(to: UInt8.self)
                        launch.directoryLength = strlen(directory)
                    }
                }
                return (firstCommand ? nil : shell).withCString { expression in
                    if let expression {
                        selected = ghostty_launch_command_s(shell: expression, shell_len: strlen(expression), arguments: nil, count: 0)
                    }
                    guard let plan = makeCommand(selected, launch: launch, defaults: defaults, id: id),
                          let io = makeIOWorker(defaults: defaults, command: plan) else { return nil }
                    return body(&launch, io, selected)
                }
            }
        }

        private func makeCommand(_ command: ghostty_launch_command_s, launch: SessionLaunch,
                                 defaults: ghostty_session_defaults_s, id: UInt64) -> SessionCommand? {
            func bytes(_ value: ghostty_launch_arg_s) -> SessionBytes {
                .init(bytes: value.bytes, count: value.count)
            }
            let variables = UnsafeBufferPointer(start: defaults.environment, count: defaults.environment_count).map {
                (key: bytes($0.key), value: bytes($0.value))
            }
            let arguments = UnsafeBufferPointer(start: command.arguments, count: command.count).map(bytes)
            var request = SessionCommandConfig()
            request.surfaceID = id
            request.processEnvironment = UnsafeRawPointer(environ).assumingMemoryBound(to: Optional<UnsafePointer<CChar>>.self)
            request.terminal = bytes(defaults.term)
            request.shell = defaults.shell_integration
            request.features = defaults.shell_features
            request.blink = defaults.cursor_blink
            request.compatibility = defaults.claude_compatibility
            request.cwd = .init(bytes: launch.directory, count: launch.directoryLength)
            if let shell = command.shell {
                request.expression = .init(bytes: UnsafeRawPointer(shell).assumingMemoryBound(to: UInt8.self), count: command.shell_len)
            } else if command.arguments == nil {
                let shell: StaticString = "sh"
                request.expression = .init(bytes: shell.utf8Start, count: shell.utf8CodeUnitCount)
            }
            if let path = AppResources.pathBytes { request.resources = .init(bytes: path.baseAddress, count: path.count) }
            func prepare(_ binary: UnsafePointer<CChar>?) -> SessionCommand? {
                if let binary { request.binary = .init(bytes: UnsafeRawPointer(binary).assumingMemoryBound(to: UInt8.self), count: strlen(binary)) }
                return NativeBuild.version.withCString { version in
                    request.version = .init(bytes: UnsafeRawPointer(version).assumingMemoryBound(to: UInt8.self), count: strlen(version))
                    request.arguments = arguments
                    request.overrides = variables
                    request.surfaceEnvironment = environmentVariables
                    return try? SessionCommand(request)
                }
            }
            if let binary = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent() {
                return binary.withUnsafeFileSystemRepresentation(prepare)
            }
            return prepare(nil)
        }
    }
}

nonisolated extension ghostty_session_policy_s {
    /// A reload replaces the entire value. The transient pointers below never
    /// outlive this event, even if a key binding closes its own pane.
    func mappedModifiers(_ mods: UInt16) -> UInt16 {
        guard remaps.count != 0 else { return mods }
        return withUnsafeBytes(of: remaps.sources) { sources in
            withUnsafeBytes(of: remaps.targets) { targets in
                mappedKeyModifiers(.init(sources: sources.bindMemory(to: UInt16.self).baseAddress,
                                         targets: targets.bindMemory(to: UInt16.self).baseAddress, count: remaps.count), mods)
            }
        }
    }
}
