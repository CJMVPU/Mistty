import AppKit
import AppIntents

/// App intent that invokes a command palette entry.
struct CommandPaletteIntent: AppIntent {
    static let title: LocalizedStringResource = "Invoke Command Palette Action"

    @Parameter(
        title: "Terminal",
        description: "The terminal to base available commands from."
    )
    var terminal: TerminalEntity

    @Parameter(
        title: "Command",
        description: "The command to invoke.",
        optionsProvider: CommandQuery()
    )
    var command: CommandEntity

    static let supportedModes: IntentModes = .background

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        guard await requestIntentPermission() else {
            throw MisttyIntentError.permissionDenied
        }

        guard let surface = terminal.surfaceModel else {
            throw MisttyIntentError.surfaceNotFound
        }

        let performed = surface.perform(action: command.action)
        return .result(value: performed)
    }
}
