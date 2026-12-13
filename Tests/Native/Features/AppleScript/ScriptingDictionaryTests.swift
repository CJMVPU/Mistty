import AppKit
import Testing
@testable import Mistty

/// Exercise Cocoa's script dictionary and selectors in the test host. Cross-app
/// Automation authorization is checked separately from the scripting API.
@MainActor struct ScriptingDictionaryTests {
    @Test func loadedApplicationCanEnumerateItsWindowsAndTerminals() throws {
        let delegate = try #require(NSApp.delegate as? AppDelegate)
        try #require(NSApp.isAppleScriptEnabled)
        var config = TerminalRuntime.SurfaceConfiguration()
        config.command = "/bin/cat"
        let controller = TerminalController(delegate.mistty, withBaseConfig: config)
        let window = try #require(controller.window)
        defer { window.close() }
        window.orderFront(nil)
        let terminal = try #require(controller.surfaceTree.root?.leaves().first)
        let path = Bundle.main.bundlePath.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = try #require(NSAppleScript(source: """
        with timeout of 5 seconds
            tell application "\(path)"
                return {name, count of windows, count of terminals, id of terminal id "\(terminal.id.uuidString)"}
            end tell
        end timeout
        """))
        var error: NSDictionary?
        let response = script.executeAndReturnError(&error)
        try #require(error == nil, "AppleScript failed: \(String(describing: error))")
        try #require(response.numberOfItems == 4)
        #expect(response.atIndex(1)?.stringValue == "Mistty")
        #expect(response.atIndex(2)?.int32Value == Int32(NSApp.scriptWindows.count))
        #expect(response.atIndex(3)?.int32Value == Int32(NSApp.terminals.count))
        #expect(response.atIndex(4)?.stringValue == terminal.id.uuidString)
    }
}
