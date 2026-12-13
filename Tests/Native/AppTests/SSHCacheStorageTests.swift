import Foundation
import Testing
@testable import Mistty

struct SSHCacheStorageTests {
    private func withStore(_ body: (SSHCacheStorage, URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("ssh_cache")
        try body(SSHCacheStorage(path: file.path), file)
    }

    @Test func readsLegacyRecordsAndKeepsTheLatestVersion() throws {
        try withStore { store, file in
            let legacy = "host|+1_0\nuser@host|9|v1\nuser@host|11|v2\nuser@host|11|ignored\nbroken|invalid\n"
            try Data(legacy.utf8).write(to: file)
            #expect(try store.contains("host", version: Data("unknown".utf8)))
            #expect(try !store.contains("host", version: Data("xterm-mistty".utf8)))
            #expect(try !store.contains("host", version: Data("v2".utf8)))
            #expect(try store.contains("user@host", version: Data("v2".utf8)))
            try store.add("user@host", version: Data("new".utf8), timestamp: 12)
            let entries = try store.list()
            #expect(entries.count == 2)
            #expect(entries[Data("user@host".utf8)]?.timestamp == 12)
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            #expect(attributes[.posixPermissions] as? Int == 0o600)
            #expect(try store.prune(seconds: 2, now: 13) == 1)
            #expect(try store.remove("user@host"))
            #expect(try !store.remove("user@host"))
            try store.clear()
            try store.clear()
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }
    }

    @Test func rejectsOversizedFilesWithoutReplacingThem() throws {
        try withStore { store, file in
            let original = Data(repeating: 65, count: 512 * 1024)
            try original.write(to: file)
            #expect(throws: SSHCacheStorage.Failure.self) { try store.add("host", version: Data(), timestamp: 1) }
            let preserved = try Data(contentsOf: file)
            #expect(preserved == original)
        }
    }

    @Test func validatesDestinationsForBothClients() {
        for valid in ["host", "user@host.example.", "_name@127.0.0.1", "user@::1", "2001:db8::1"] {
            #expect(SSHCacheStorage.valid(valid))
        }
        for invalid in ["", ".", "-host", "host..local", "bad@@host", "@host", "host:2222", "fe80::1%en0"] {
            #expect(!SSHCacheStorage.valid(invalid))
        }
    }
}
