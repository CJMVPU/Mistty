import AppKit

/// Handler for the `send mouse button` AppleScript command defined in `Mistty.sdef`.
///
/// Cocoa scripting instantiates this class because the command's `<cocoa>` element
/// specifies `class="MisttyScriptMouseButtonCommand"`. The runtime calls
/// `performDefaultImplementation()` to execute the command.
@MainActor
@objc(MisttyScriptMouseButtonCommand)
final class ScriptMouseButtonCommand: ScriptSurfaceCommand {
    // Swift requires this explicit nonisolated override on each Cocoa subclass.
    nonisolated override init(commandDescription: NSScriptCommandDescription) {
        super.init(commandDescription: commandDescription)
    }

    override func performOnMainActor() {
        guard let buttonCode = directParameter as? UInt32,
              let button = ScriptMouseButtonValue(code: buttonCode) else {
            scriptErrorNumber = errAEParamMissed
            scriptErrorString = "Missing or unknown mouse button."
            return
        }

        guard let surface = resolveSurface() else { return }

        let action: TerminalRuntime.Input.MouseState
        if let actionCode = evaluatedArguments?["action"] as? UInt32 {
            switch actionCode {
            case "MIpr".fourCharCode: action = .press
            case "MIrl".fourCharCode: action = .release
            default: action = .press
            }
        } else {
            action = .press
        }

        let mods: TerminalRuntime.Input.Mods
        if let modsString = evaluatedArguments?["modifiers"] as? String {
            guard let parsed = TerminalRuntime.Input.Mods(scriptModifiers: modsString) else {
                scriptErrorNumber = errAECoercionFail
                scriptErrorString = "Unknown modifier in: \(modsString)"
                return
            }
            mods = parsed
        } else {
            mods = []
        }

        let mouseEvent = TerminalRuntime.Input.MouseButtonEvent(
            action: action,
            button: button.misttyButton,
            mods: mods
        )
        surface.sendMouseButton(mouseEvent)

        return
    }
}

/// Four-character codes matching the `mouse button` enumeration in `Mistty.sdef`.
private enum ScriptMouseButtonValue {
    case left
    case right
    case middle

    init?(code: UInt32) {
        switch code {
        case "MMlf".fourCharCode: self = .left
        case "MMrt".fourCharCode: self = .right
        case "MMmd".fourCharCode: self = .middle
        default: return nil
        }
    }

    var misttyButton: TerminalRuntime.Input.MouseButton {
        switch self {
        case .left: .left
        case .right: .right
        case .middle: .middle
        }
    }
}
