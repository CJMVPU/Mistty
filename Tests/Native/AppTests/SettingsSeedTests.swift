import Foundation
import Testing
@testable import Mistty

@MainActor struct SettingsSeedTests {
    private func withSource(_ body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root.appendingPathComponent("config.mistty"))
    }

    @Test func codepointMappingsSurviveSeedOverridesAndValidationFailure() throws {
        try withSource { source in
            let text = """
            font-codepoint-map = U+41-U+43, U+2603=My Mono
            clipboard-codepoint-map = U+2500-U+2503=U+002D
            clipboard-codepoint-map = U+03A3=Σ=SUM
            """
            try text.write(to: source, atomically: true, encoding: .utf8)
            let store = SettingsStore(directory: source.deletingLastPathComponent().appendingPathComponent("Settings"), seed: source)
            let loaded = try #require(store.load(cli: false))
            #expect(loaded.errors.isEmpty)
            let font = try #require(SettingsField.byKey["font-codepoint-map"])
            let clipboard = try #require(SettingsField.byKey["clipboard-codepoint-map"])
            #expect(font.isPairList && clipboard.isPairList)
            #expect(SettingsField.values(from: loaded.formattedEntry(font.key)) == ["U+0041-U+0043=My Mono", "U+2603=My Mono"])
            #expect(SettingsField.values(from: loaded.formattedEntry(clipboard.key)) == ["U+2500-U+2503=U+002D", "U+03A3=Σ=SUM"])

            let record = try store.read()
            var input = record.current
            input.values[clipboard.key] = "U+1f600=笑\nU+1F600=U+00_21"
            let saved = try store.save(input, revision: record.revision)
            let reloaded = try #require(store.load(cli: false))
            #expect(SettingsField.values(from: reloaded.formattedEntry(clipboard.key)) == ["U+1F600=笑", "U+1F600=U+0021"])
            let bytes = try Data(contentsOf: store.url)
            input.values[clipboard.key] = "U+0061,U+oops=X"
            #expect(store.evaluate(input).diagnostics.contains { $0.key == clipboard.key })
            #expect(throws: SettingsStore.Failure.self) { try store.save(input, revision: saved.revision) }
            #expect(try Data(contentsOf: store.url) == bytes)
            #expect(try String(contentsOf: source, encoding: .utf8) == text)
        }
    }
}
