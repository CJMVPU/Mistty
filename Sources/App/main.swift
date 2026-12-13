import AppKit

let commands = NativeCommand.allCases.map(\.rawValue)
let arguments = CommandLine.arguments
let launch = TerminalRuntime.Launch.select(Array(arguments.dropFirst()), commands: commands)

if launch == .invalid {
    TerminalRuntime.logger.critical("Invalid command line")
    if TerminalRuntime.launchSource != .app {
        FileHandle.standardError.write(
            "Mistty failed to initialize! If you're executing mistty from the command line\n" +
            "then this is usually because an invalid action or multiple actions were specified.\n" +
            "Actions start with the `+` character.\n\n" +
            "View all available actions by running `mistty +help`.\n")
    }
    exit(1)
}

_ = ApplicationProcess.inheritedLimits
if case .command(let index) = launch {
    exit(TerminalRuntime.Launch.commandStatus(NativeCommand.allCases[index], arguments: arguments))
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
delegate.installMainMenu()
withExtendedLifetime(delegate) {
    application.run()
}
