import Foundation

/// App and command-line readers use the same settings and theme paths.
nonisolated enum ConfigurationPath: Int32 {
    case legacy, settings, themes, bundledThemes

    private var relativePath: String {
        switch self {
        case .legacy: "config.mistty"
        case .settings: "Settings/settings.json"
        case .themes, .bundledThemes: "themes"
        }
    }

    var appURL: URL? {
        if self == .bundledThemes {
            return AppResources.directory?.appendingPathComponent(relativePath, isDirectory: true)
        }
        return Bundle.main.bundleIdentifier.flatMap { supportURL(bundleIdentifier: $0) }
    }

    func bytes(bundleIdentifier: String) -> [UInt8]? {
        if self == .bundledThemes {
            guard let resources = AppResources.pathBytes, !resources.isEmpty else { return nil }
            var path = Array(resources)
            if path.last != 47 { path.append(47) }
            path.append(contentsOf: relativePath.utf8)
            return path
        }

        return supportURL(bundleIdentifier: bundleIdentifier).map { Array($0.path.utf8) }
    }

    func supportURL(bundleIdentifier: String) -> URL? {
        guard let root = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: true) else { return nil }
        return supportURL(bundleIdentifier: bundleIdentifier, root: root)
    }

    func supportURL(bundleIdentifier: String, root: URL) -> URL {
        root.appendingPathComponent(bundleIdentifier, isDirectory: true)
            .appendingPathComponent(relativePath, isDirectory: self == .themes)
    }
}
