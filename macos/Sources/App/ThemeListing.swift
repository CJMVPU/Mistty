import Darwin
import Foundation

nonisolated struct ThemeListing {
    enum Filter: String { case all, dark, light }
    var filter: Filter = .all
    var paths = false

    private struct Entry {
        let name: [UInt8]
        let path: [UInt8]
        let location: ConfigurationTheme.Location
        let sortKey: [UInt8]
    }

    func run() throws -> Int32 {
        let identifier = Bundle.main.bundleIdentifier ?? "com.cjmvpu.cghostty"
        return try run(directory: { $0.path.bytes(bundleIdentifier: identifier) },
                       output: FileHandle.standardOutput, errors: FileHandle.standardError)
    }

    func run(directory: (ConfigurationTheme.Location) -> [UInt8]?, output: FileHandle, errors: FileHandle) throws -> Int32 {
        var entries: [Entry] = []
        for location in ConfigurationTheme.Location.allCases {
            guard let path = directory(location) else {
                if location == .resources {
                    try errors.write(contentsOf: Data("Could not find the Mistty resources directory. Please ensure that Mistty is installed correctly.\n".utf8))
                }
                continue
            }
            try collect(path, location: location, into: &entries, errors: errors)
        }
        guard !entries.isEmpty else {
            try errors.write(contentsOf: Data("No themes found, check to make sure that the themes were installed correctly.".utf8))
            return 1
        }
        entries.withUnsafeMutableBufferPointer { buffer in
            PatternDefeatingSort(elements: buffer, precedes: { $0.sortKey.lexicographicallyPrecedes($1.sortKey) }).sort()
        }
        let result = ConfigurationOutput(capacity: 4096) { try output.write(contentsOf: $0) }
        for entry in entries {
            if filter != .all {
                let rgb = try ConfigurationStorage.themeBackground(path: entry.path)
                let luminance = 0.2126 * (Float(rgb.red) / 255) + 0.7152 * (Float(rgb.green) / 255) + 0.0722 * (Float(rgb.blue) / 255)
                if (luminance < 0.5) != (filter == .dark) { continue }
            }
            try result.append(entry.name)
            try result.append(" (".utf8)
            try result.append((entry.location == .user ? "user" : "resources").utf8)
            if paths {
                try result.append(") ".utf8)
                try result.append(entry.path)
                try result.append("\n".utf8)
            } else {
                try result.append(")\n".utf8)
            }
        }
        try result.flush()
        return 0
    }

    private func collect(_ path: [UInt8], location: ConfigurationTheme.Location, into entries: inout [Entry], errors: FileHandle) throws {
        guard let stream = (path + [0]).withUnsafeBytes({ opendir($0.baseAddress!.assumingMemoryBound(to: CChar.self)) }) else {
            let code = errno
            if code != ENOENT {
                var message = Data("error trying to open ".utf8)
                message.append(contentsOf: path)
                message.append(contentsOf: ": error.\(ConfigurationFile.openError(code))\n".utf8)
                try errors.write(contentsOf: message)
            }
            return
        }
        defer { closedir(stream) }
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                if errno != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                break
            }
            guard entry.pointee.d_type == DT_REG || entry.pointee.d_type == DT_LNK else { continue }
            let count = Int(entry.pointee.d_namlen)
            let name = withUnsafeBytes(of: &entry.pointee.d_name) { Array($0.prefix(count)) }
            guard !name.elementsEqual(".DS_Store".utf8) else { continue }
            let key = name.map { (65...90).contains($0) ? $0 + 32 : $0 }
            entries.append(Entry(name: name, path: path + (path.last == 47 ? [] : [47]) + name, location: location, sortKey: key))
        }
    }
}
