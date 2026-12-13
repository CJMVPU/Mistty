import AppKit

@MainActor final class SettingsThemeCatalog {
    static let shared = SettingsThemeCatalog(directories: ConfigurationTheme.directories)
    private let directories: [URL]
    private var signatures: [URL: Date]?
    private var cached: [String] = []

    init(directories: [URL]) {
        var seen = Set<URL>()
        self.directories = directories.filter { seen.insert($0).inserted }
    }

    func load() -> [String] {
        let current = Dictionary(uniqueKeysWithValues: directories.map { directory in
            let date = (try? FileManager.default.attributesOfItem(atPath: directory.resolvingSymlinksInPath().path)[.modificationDate]) as? Date ?? .distantPast
            return (directory, date)
        })
        guard current != signatures else { return cached }
        signatures = current
        cached = Set(directories.flatMap { directory in
            ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey], options: .skipsHiddenFiles)) ?? [])
                .filter { (try? $0.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }.map(\.lastPathComponent)
        }).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        return cached
    }
}
