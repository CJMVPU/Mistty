import Foundation
import GhosttyKit

nonisolated struct ConfigurationListing {
    var defaults = false
    var changesOnly = true
    var docs = false
    var template = false
    var usePager = true

    func write() throws {
        try CommandReference.withOutput(usePager: usePager) { file, paged in
            let current = try Self.load(defaults: defaults)
            let base = !defaults && changesOnly ? try Self.load(defaults: true) : nil
            let descriptions = docs ? try CommandReference.load().options : [:]
            let output = ConfigurationOutput(capacity: 4096) { try file.write(contentsOf: $0) }
            do {
                try withExtendedLifetime((current, base)) {
                    try SettingsValues(current.value, current.metadata).writeConfiguration(
                        comparedTo: base.map { SettingsValues($0.value, $0.metadata) }, docs: descriptions, into: output)
                }
            } catch {
                if paged { try? output.flush() }
                throw error
            }
            try output.flush()
        }
    }

    static func load(defaults: Bool) throws -> ConfigurationStorage {
        var request = ConfigurationRequest()
        request.input = defaults ? .bytes : .defaults
        request.cli = !defaults
        request.finalize = !defaults
        return try ConfigurationStorage.compileStrict(&request)
    }
}
