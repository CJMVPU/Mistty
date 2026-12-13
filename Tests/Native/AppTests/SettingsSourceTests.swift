import Foundation
import Darwin
import Testing
@testable import Mistty

@MainActor struct SettingsSourceTests {
    @Test func recordEncodingAndEditorDecodingPreserveTheSchemaOneWireFormat() throws {
        let revision = try #require(UUID(uuidString: "01234567-89AB-CDEF-0123-456789ABCDEF"))
        let layer = SettingsStore.Layer(text: "# keep\n", source: URL(fileURLWithPath: "/tmp/import"))
        let record = SettingsStore.Record(revision: revision, current: .init(layers: [layer], values: ["title": "A"]))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let expected = ##"{"current":{"layers":[{"source":"\/tmp\/import","text":"# keep\n"}],"values":{"title":"A"}},"revision":"01234567-89AB-CDEF-0123-456789ABCDEF","schema":1}"##
        #expect(try encoder.encode(record) == Data(expected.utf8))
        let duplicate = expected.replacingOccurrences(of: #""title":"A""#, with: #""title":"first","title":"last""#)
        #expect(try JSONDecoder().decode(SettingsStore.Record.self, from: Data(duplicate.utf8)).current.values["title"] == "first")
        let incomplete = #"{"schema":1,"revision":"01234567-89AB-CDEF-0123-456789ABCDEF","current":{}}"#
        #expect(throws: (any Error).self) { try JSONDecoder().decode(SettingsStore.Record.self, from: Data(incomplete.utf8)) }
    }

    private func withSource(_ body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root.appendingPathComponent("config.mistty"))
    }

    /// Foundation and the core may represent /var and /private/var differently.
    /// Compare file identities while keeping content and ordering assertions exact.
    private func sourcePaths(_ urls: [URL]) throws -> [String] {
        try urls.map { url in
            guard let path = url.path.withCString({ realpath($0, nil) }) else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            defer { free(path) }
            return String(cString: path)
        }
    }

    @Test func recursiveLoadingReportsFaultsInOrderAndRetainsEveryReadableSnapshot() throws {
        try withSource { source in
            let root = source.deletingLastPathComponent()
            let empty = root.appendingPathComponent("empty")
            let missing = root.appendingPathComponent("missing")
            let pipe = root.appendingPathComponent("fifo")
            let loop = root.appendingPathComponent("loop")
            let last = root.appendingPathComponent("last")
            try Data().write(to: empty)
            try "title = final".write(to: last, atomically: true, encoding: .utf8)
            try FileManager.default.createSymbolicLink(atPath: loop.path, withDestinationPath: loop.path)
            try #require(mkfifo(pipe.path, 0o600) == 0)
            let paths = [empty.path, "?" + missing.path, missing.path, missing.path + "2", root.path, pipe.path, loop.path, last.path]
            let text = paths.map { "config-file = " + $0 }.joined(separator: "\n")
            let config = try #require(TerminalRuntime.ConfigHandle.load(data: Data(text.utf8), source: source))
            #expect(config.errors == [
                "config-file \(missing.path): cycle detected",
                "error opening config-file \(missing.path)2: error.FileNotFound",
                "config-file \(root.path): not reading because file type is directory",
                "config-file \(pipe.path): not reading because file type is named_pipe",
                "error opening config-file \(loop.path): error.SymLinkLoop"
            ])
            #expect(config.formattedEntry("title") == "title = final\n")
            #expect(try config.sourceFiles().map(\.text) == [text, "", "title = final"])
        }
    }

    @Test func invalidSourceBytesKeepTheOriginalMigrationError() throws {
        try withSource { source in
            let config = try #require(TerminalRuntime.ConfigHandle.load(data: Data([35, 255, 10]), source: source))
            do {
                _ = try config.sourceFiles()
                Issue.record("Expected the binary source to fail UTF-8 migration")
            } catch let DecodingError.typeMismatch(_, details) {
                #expect(details.codingPath.first?.intValue == 0)
                #expect(details.codingPath.last?.stringValue == "text")
                #expect(details.debugDescription == "Expected to decode String but found an array instead.")
            }
        }
    }

    @Test func seedPreservesSourceThatClearsIncludeList() throws {
        try withSource { source in
            let child = source.deletingLastPathComponent().appendingPathComponent("child.conf")
            let rootText = "font-size = 18\nconfig-file = child.conf\nconfig-file = skipped.conf\n"
            let childText = "font-size = 23\nconfig-file =\n"
            try rootText.write(to: source, atomically: true, encoding: .utf8)
            try childText.write(to: child, atomically: true, encoding: .utf8)
            let checked = try #require(TerminalRuntime.ConfigHandle.load(data: Data(rootText.utf8), source: source))
            #expect(checked.errors.isEmpty)
            let snapshot = try checked.sourceFiles()
            #expect(snapshot.map(\.text) == [rootText, childText])
            #expect(try sourcePaths(snapshot.map(\.source)) == sourcePaths([source, child]))
            let store = SettingsStore(directory: source.deletingLastPathComponent().appendingPathComponent("Settings"), seed: source)
            let config = try #require(store.load(cli: false))
            #expect(config.errors.isEmpty)
            #expect(config.formattedEntry("font-size") == "font-size = 23\n")
            #expect(try store.read().current.layers == snapshot)
            try FileManager.default.removeItem(at: source)
            try FileManager.default.removeItem(at: child)
            let restarted = try #require(SettingsStore(directory: source.deletingLastPathComponent().appendingPathComponent("Settings"), seed: source).load(cli: false))
            #expect(restarted.errors.isEmpty)
            #expect(restarted.formattedEntry("font-size") == "font-size = 23\n")
        }
    }

    @Test func seedPreservesActualOrderWhenChildReplacesIncludeList() throws {
        try withSource { source in
            let root = source.deletingLastPathComponent()
            let child = root.appendingPathComponent("child.conf")
            let grandchild = root.appendingPathComponent("grandchild.conf")
            let light = root.appendingPathComponent("Light")
            let rootText = "theme = \(light.path)\nconfig-file = child.conf\nconfig-file = abandoned.conf\n"
            let childText = "font-size = 23\nconfig-file =\nconfig-file = ?not-read.conf\nconfig-file = grandchild.conf\n"
            let grandchildText = "title = Nested\n"
            try rootText.write(to: source, atomically: true, encoding: .utf8)
            try childText.write(to: child, atomically: true, encoding: .utf8)
            try grandchildText.write(to: grandchild, atomically: true, encoding: .utf8)
            try "background = #123456".write(to: light, atomically: true, encoding: .utf8)
            let checked = try #require(TerminalRuntime.ConfigHandle.load(data: Data(rootText.utf8), source: source))
            #expect(checked.errors.isEmpty)
            let snapshot = try checked.sourceFiles()
            #expect(snapshot.map(\.text) == [rootText, childText, grandchildText])
            #expect(try sourcePaths(snapshot.map(\.source)) == sourcePaths([source, child, grandchild]))
            let clone = TerminalRuntime.ConfigHandle(adopting: checked.storage)
            #expect(try clone.sourceFiles() == snapshot)
            let store = SettingsStore(directory: source.deletingLastPathComponent().appendingPathComponent("Settings"), seed: source)
            let config = try #require(store.load(cli: false))
            #expect(config.errors.isEmpty)
            #expect(config.formattedEntry("font-size") == "font-size = 23\n")
            #expect(config.formattedEntry("title") == "title = Nested\n")
            #expect(try store.read().current.layers == snapshot)
        }
    }
}
