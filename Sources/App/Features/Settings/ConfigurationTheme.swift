import Foundation

/// Resolves the theme for this appearance and owns its descriptor while the
/// typed configuration applies the theme and replays the user's overrides.
nonisolated enum ConfigurationTheme {
    enum Location: CaseIterable {
        case user, resources

        var path: ConfigurationPath { self == .user ? .themes : .bundledThemes }
    }

    static var directories: [URL] { Location.allCases.compactMap { $0.path.appURL } }
    typealias Bytes = [UInt8]

    static func load(_ name: Bytes, directory: (Location) -> Bytes?, visit: (Bytes, Int32) -> Bool, report: (Bytes) -> Bool) -> Bool {
        if name.first == 47 {
            return open(name, path: name, absolute: true, visit: visit, report: report) ?? report(
                Array("failed to load theme from the path \"".utf8) + name + "\"".utf8)
        }
        if name.contains(47) {
            return report(Array("theme \"".utf8) + name + "\" cannot include path separators unless it is an absolute path".utf8)
        }

        var attempted: [Bytes] = []
        for location in Location.allCases {
            guard var path = directory(location) else { continue }
            if !name.isEmpty {
                if path.last != 47 { path.append(47) }
                path.append(contentsOf: name)
            }
            if let result = open(name, path: path, absolute: false, visit: visit, report: report) { return result }
            attempted.append(path)
        }
        for path in attempted {
            guard report(Array("theme \"".utf8) + name + "\" not found, tried path \"".utf8 + path + "\"".utf8) else { return false }
        }
        return true
    }

    /// A missing file advances the search. Any other result ends it at this location.
    private static func open(_ name: Bytes, path: Bytes, absolute: Bool, visit: (Bytes, Int32) -> Bool, report: (Bytes) -> Bool) -> Bool? {
        let descriptor: Int32
        do {
            descriptor = try path.withUnsafeBufferPointer { try ConfigurationFile.open($0, allowEmpty: true) }
        } catch let error as ConfigurationFile.Failure {
            let prefix = Array("not reading theme from \"".utf8) + name + "\": ".utf8
            switch error {
            case .open(ENOENT), .open(ESRCH): return nil
            case .open(let code):
                let message = absolute ? Array("failed to load theme from the path \"".utf8) + path
                                       : Array("failed to load theme \"".utf8) + name + "\" from the file \"".utf8 + path
                return report(message + "\": error.".utf8 + ConfigurationFile.openError(code).utf8)
            case .kind(let kind): return report(prefix + "it is a ".utf8 + ConfigurationFile.kind(kind).utf8)
            case .stat(let code): return report(prefix + "error.".utf8 + ConfigurationFile.openError(code).utf8)
            case .empty: return false
            }
        } catch { return false }
        defer { close(descriptor) }
        return visit(path, descriptor)
    }
}
