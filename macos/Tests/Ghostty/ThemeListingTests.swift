import Foundation
import Testing
@testable import Ghostty

struct ThemeListingTests {
    @Test func listingKeepsBothLocationsAndFiltersEachFileFromDefaults() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let user = root.appendingPathComponent("user")
        let bundled = root.appendingPathComponent("bundled")
        for dir in [user, bundled] { try files.createDirectory(at: dir, withIntermediateDirectories: true) }
        defer { try? files.removeItem(at: root) }
        try Data("background = #ffffff\n".utf8).write(to: user.appendingPathComponent("Shared"))
        try Data("foreground = #ffffff\nconfig-file = Shared\n".utf8).write(to: bundled.appendingPathComponent("alpha"))
        try Data("# keep the default background\n".utf8).write(to: bundled.appendingPathComponent("Shared"))
        try Data().write(to: bundled.appendingPathComponent(".DS_Store"))
        try files.createSymbolicLink(at: user.appendingPathComponent("Alias"), withDestinationURL: user.appendingPathComponent("Shared"))
        func listing(_ filter: ThemeListing.Filter, paths: Bool = false) throws -> String {
            let output = Pipe()
            let status = try ThemeListing(filter: filter, paths: paths).run(directory: {
                Array(($0 == .user ? user : bundled).path.utf8)
            }, output: output.fileHandleForWriting, errors: .standardError)
            #expect(status == 0)
            try output.fileHandleForWriting.close()
            let bytes = try output.fileHandleForReading.readToEnd() ?? Data()
            return try #require(String(bytes: bytes, encoding: .utf8))
        }
        #expect(try listing(.all) == "Alias (user)\nalpha (resources)\nShared (user)\nShared (resources)\n")
        #expect(try listing(.light, paths: true) == "Alias (user) \(user.path)/Alias\nShared (user) \(user.path)/Shared\n")
        #expect(try listing(.dark) == "alpha (resources)\nShared (resources)\n")
        try Data().write(to: bundled.appendingPathComponent("Shared"))
        #expect(throws: ConfigurationStorage.ParseFailure.self) { try listing(.dark) }
    }
}
