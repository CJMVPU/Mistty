# macOS Mistty Application (Apple Silicon only)

- Use `swiftlint` for formatting and linting Swift code.
- Use `macos/build.nu` to build the app. It prepares native inputs automatically.
  To prepare inputs separately, run `python3 scripts/build.py native --inputs-only`.
  - Build: `macos/build.nu [--configuration Debug] [--action build]`
  - Output: `macos/build/<configuration>/Mistty.app` (e.g. `macos/build/Debug/Mistty.app`)
- Run unit tests directly with `macos/build.nu --action test`

## AppleScript

- The AppleScript scripting definition is in `macos/Ghostty.sdef`.
- Guard AppleScript entry points and object accessors with the
  `macos-applescript` configuration (use `NSApp.isAppleScriptEnabled`
  and `NSApp.validateScript(command:)` where applicable).
- In `macos/Ghostty.sdef`, keep top-level definitions in this order:
  1. Classes
  2. Records
  3. Enums
  4. Commands
- Test AppleScript support:
  (1) Build with `macos/build.nu`
  (2) Launch and activate the app via osascript using the absolute path
      to the built app bundle:
      `osascript -e 'tell application "<absolute path to build/Debug/Mistty.app>" to activate'`
  (3) Wait a few seconds for the app to fully launch and open a terminal.
  (4) Run test scripts with `osascript`, always targeting the app by
      its absolute path (not by name) to avoid calling the wrong
      application.
  (5) When done, quit via:
      `osascript -e 'tell application "<absolute path to build/Debug/Mistty.app>" to quit'`
