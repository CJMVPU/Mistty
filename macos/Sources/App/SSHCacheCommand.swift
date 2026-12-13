import Foundation

nonisolated enum SSHCacheCommand {
    static func run(_ flags: [String], version: String, help: () throws -> Int32) throws -> Int32 {
        func error(_ text: String, status: Int32 = 2) throws -> Int32 {
            try FileHandle.standardError.write(contentsOf: Data("Error: \(text)\n".utf8))
            return status
        }
        var query: String?
        var options: [String] = []
        for flag in flags {
            let key: String
            if flag.hasPrefix("--host=") {
                key = String(flag.dropFirst(7))
                let warning = "Warning: --host is deprecated; pass the destination directly, e.g. `mistty +ssh-cache \(key)`.\n"
                try FileHandle.standardError.write(contentsOf: Data(warning.utf8))
            } else if flag.hasPrefix("-") {
                options.append(flag)
                continue
            } else { key = flag }
            guard query == nil else { return try error("only one destination may be specified.") }
            query = key
        }
        var clear = false
        var add: String?, remove: String?
        var prune: UInt64?
        for flag in options {
            if flag == "-h" || flag == "--help" { return try help() }
            let pair = flag.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let value = pair.count > 1 ? String(pair[1]) : nil
            switch pair.first {
            case "--clear":
                switch value {
                case nil, "1", "t", "T", "true": clear = true
                case "", "0", "f", "F", "false": clear = false
                default: return try error("invalid flag value.")
                }
            case "--add", "--remove":
                guard let value else { return try error("invalid flag value.") }
                if pair[0] == "--add" { add = value.isEmpty ? nil : value } else { remove = value.isEmpty ? nil : value }
            case "--prune":
                guard let value else { return try error("invalid flag value.") }
                if value.isEmpty { prune = nil } else {
                    guard let duration = try? Array(value.utf8).withUnsafeBufferPointer(ConfigurationDuration.parse) else {
                        return try error("invalid flag value.")
                    }
                    prune = duration / 1_000_000_000
                }
            default: return try error("unknown flag.")
            }
        }
        guard [query != nil, clear, add != nil, remove != nil, prune != nil].filter({ $0 }).count <= 1 else {
            return try error("only one of a destination, --clear, --add, --remove, or --prune may be specified.")
        }
        let cache = SSHCacheStorage.current
        let now = Int64(Date.now.timeIntervalSince1970)
        var operation = "read cache '\(cache.path)'"
        do {
            if clear {
                operation = "clear cache '\(cache.path)'"
                try cache.clear()
            } else if let add {
                operation = "add '\(add)' to cache '\(cache.path)'"
                try cache.add(add, version: Data(version.utf8), timestamp: now)
            } else if let remove {
                operation = "remove '\(remove)' from cache '\(cache.path)'"
                guard try cache.remove(remove) else { return try error("'\(remove)' is not in the cache.", status: 1) }
            } else if let prune {
                guard prune > 0 else { return try error("--prune requires a duration of at least one second.") }
                operation = "prune cache '\(cache.path)'"
                let removed = try cache.prune(seconds: prune, now: now)
                try FileHandle.standardOutput.write(contentsOf: Data("Pruned cache entries: \(removed)\n".utf8))
            } else {
                var entries = try cache.list()
                if let query {
                    guard SSHCacheStorage.valid(query) else { throw SSHCacheStorage.Failure.invalid }
                    let match = Data(query.utf8)
                    entries = entries.filter { key, _ in
                        if query.contains("@") { return key == match }
                        guard let at = key.firstIndex(of: 64) else { return key == match }
                        return key.suffix(from: at + 1) == match
                    }
                    if entries.isEmpty { return 1 }
                }
                let width = entries.keys.map(\.count).max() ?? 0
                var output = Data()
                for (key, entry) in entries.sorted(by: { $0.key.lexicographicallyPrecedes($1.key) }) {
                    output.append(key)
                    output.append(Data(repeating: 32, count: width - key.count + 2))
                    output.append(contentsOf: SSHCacheListing.timestamp(entry.timestamp, relativeTo: now).utf8)
                    output.append(10)
                }
                try FileHandle.standardOutput.write(contentsOf: output)
            }
            return 0
        } catch let failure as SSHCacheStorage.Failure {
            if failure.code == SSHCacheStorage.Failure.invalid.code, let dest = query ?? add ?? remove {
                return try error("invalid destination '\(dest)' (expected hostname or user@hostname)")
            }
            return try error("unable to \(operation): \(failure.name)", status: 1)
        }
    }
}
