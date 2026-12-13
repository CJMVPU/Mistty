import Foundation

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
                    try SettingsValues(current.value).writeConfiguration(
                        comparedTo: base.map { SettingsValues($0.value) }, docs: descriptions, into: output)
                }
            } catch {
                if paged { try? output.flush() }
                throw error
            }
            try output.flush()
        }
    }

    static func load(defaults: Bool) throws -> ConfigurationStorage {
        try ConfigurationStorage.compileStrict(.init(input: defaults ? .empty : .defaults, cli: !defaults, finalize: !defaults))
    }
}
