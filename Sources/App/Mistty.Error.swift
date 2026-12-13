extension TerminalRuntime {
    enum Error: Swift.Error, CustomLocalizedStringResourceConvertible {
        case sessionCreationFailed

        var localizedStringResource: LocalizedStringResource {
            switch self {
            case .sessionCreationFailed: return "Mistty could not start the terminal session."
            }
        }
    }
}
