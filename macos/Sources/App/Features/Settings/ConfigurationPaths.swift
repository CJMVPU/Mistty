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

    // Keep each settings store together with its lock, backups and relative includes.
    // Upgrades continue using the original directory until a new profile exists.
    func supportURL(bundleIdentifier: String, root: URL) -> URL {
        let identifier = bundleIdentifier.replacingOccurrences(of: "com.cjmvpu.cghostty", with: "com.cjmvpu.mistty")
        let current = root.appendingPathComponent(identifier, isDirectory: true)
        let original = root.appendingPathComponent(bundleIdentifier, isDirectory: true)
        func exists(_ directory: URL, _ path: String) -> Bool {
            FileManager.default.fileExists(atPath: directory.appendingPathComponent(path).path)
        }
        if self == .themes {
            let base = exists(current, relativePath) ? current : (exists(original, relativePath) ? original : current)
            return base.appendingPathComponent(relativePath, isDirectory: true)
        }
        let directory = [current, original].first {
            exists($0, ConfigurationPath.settings.relativePath) || exists($0, "config.mistty") || exists($0, "config.ghostty")
        } ?? current
        if self == .legacy && !exists(directory, relativePath) && exists(directory, "config.ghostty") {
            return directory.appendingPathComponent("config.ghostty")
        }
        return directory.appendingPathComponent(relativePath)
    }
}
