# Command-line actions

Edit `commands.json` to change command order, help text or completion options.
The native build generates the Swift command enum from this catalog. Its
exhaustive switch lives in `macos/Sources/App/Bridge/Ghostty.Launch.swift`.
The same catalog feeds the shell completions and command-line manual.
