// Run before replacing the installed app. Nothing in Mistty looks up retired domains.
import AppKit
import Foundation

let files = FileManager.default
let defaults = UserDefaults.standard
let home = files.homeDirectoryForCurrentUser
let support = home.appendingPathComponent("Library/Application Support", isDirectory: true)
let destination = "com.cjmvpu.mistty"

func require(_ condition: Bool, _ message: String) throws {
    if !condition { throw NSError(domain: "Mistty.Profile", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}

// Use the domain operation to remove both the preference keys and their plist.
@MainActor func retirePreferences(_ id: String) throws {
    let url = home.appendingPathComponent("Library/Preferences").appendingPathComponent(id + ".plist")
    guard files.fileExists(atPath: url.path) || !(defaults.persistentDomain(forName: id) ?? [:]).isEmpty else { return }
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
    task.arguments = ["delete", id]
    try task.run()
    task.waitUntilExit()
    try require(task.terminationStatus == 0, "Cannot retire preferences")
    if files.fileExists(atPath: url.path) {
        let info = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
        try require(info.isRegularFile == true && info.isSymbolicLink == false, "Unexpected preference path")
        let data = try Data(contentsOf: url)
        let object = try PropertyListSerialization.propertyList(from: data, format: nil)
        try require((object as? [String: Any])?.isEmpty == true, "Preferences changed during cleanup")
        try files.removeItem(at: url)
    }
}

@MainActor struct Profile {
    let root: URL
    let sourceID: String
    let targetID: String
    var source: URL { root.appendingPathComponent(sourceID, isDirectory: true) }
    var target: URL { root.appendingPathComponent(targetID, isDirectory: true) }

    func convert(_ text: String) -> String {
        text.replacingOccurrences(of: source.path + "/config.ghostty", with: target.path + "/config.mistty")
            .replacingOccurrences(of: sourceID, with: targetID)
    }

    func layerText(_ text: String) -> String {
        convert(text).components(separatedBy: "\n").map { line in
            guard line.trimmingCharacters(in: .whitespaces).hasPrefix("#") else { return line }
            return line.replacingOccurrences(of: "cghostty", with: "mistty")
                .replacingOccurrences(of: "config.ghostty", with: "config.mistty")
        }.joined(separator: "\n")
    }

    func settings(_ data: Data) throws -> Data {
        typealias Object = [String: Any]
        guard var json = try JSONSerialization.jsonObject(with: data) as? Object,
              json["schema"] as? Int == 1, let revision = json["revision"] as? String,
              UUID(uuidString: revision) != nil, json["current"] != nil else {
            throw CocoaError(.fileReadCorruptFile)
        }
        for key in ["current", "previous"] where json[key] != nil {
            guard var input = json[key] as? Object, var layers = input["layers"] as? [[String: String]],
                  let values = input["values"] as? [String: String] else { throw CocoaError(.fileReadCorruptFile) }
            for index in layers.indices {
                guard let path = layers[index]["source"], let text = layers[index]["text"] else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                layers[index]["source"] = convert(path)
                layers[index]["text"] = layerText(text)
            }
            input["layers"] = layers
            input["values"] = values.mapValues(convert)
            json[key] = input
        }
        return try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    func preferences() throws -> [String: Any] {
        var result: [String: Any] = [:]
        for (key, value) in defaults.persistentDomain(forName: sourceID) ?? [:] {
            let name = convert(key).replacingOccurrences(of: "cghostty-settings", with: "mistty-settings")
                .replacingOccurrences(of: "CustomGhosttyIcon", with: "CustomMisttyIcon")
            try require(result[name] == nil, "Conflicting preference keys")
            if let string = value as? String { result[name] = convert(string) } else { result[name] = value }
        }
        return result
    }

    // Only retire known files. Unrecognized data and symlinks require manual review.
    func snapshot() throws -> [String: Data] {
        guard files.fileExists(atPath: source.path) else { return [:] }
        let paths = try files.subpathsOfDirectory(atPath: source.path)
        var result: [String: Data] = [:]
        for path in [""] + paths {
            let url = path.isEmpty ? source : source.appendingPathComponent(path)
            let info = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey])
            try require(info.isSymbolicLink == false, "Refusing a symlink in \(sourceID)")
            if info.isDirectory == true { continue }
            try require(info.isRegularFile == true, "Unexpected file type in \(sourceID)")
            let data = try Data(contentsOf: url)
            switch path {
            case "Settings/settings.lock", ".config-state/last-success.json":
                continue
            case "Settings/settings.json":
                result[path] = try settings(data)
            case "config.ghostty", "config.mistty":
                try require(result["config.mistty"] == nil, "Two text profiles exist in \(sourceID)")
                guard let text = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
                result["config.mistty"] = Data(layerText(text).utf8)
            default:
                if path.hasPrefix("config.ghostty.bak-") || path.hasPrefix("config.ghostty.pre-")
                    || (path.hasPrefix("config.ghostty.before-") && path.hasSuffix(".bak")) { continue }
                result[path] = data
            }
        }
        try require(result["Settings/settings.json"] != nil || result["config.mistty"] != nil,
                    "No readable profile in \(sourceID)")
        return result
    }

    func migrate(finish: Bool) throws {
        for path in [source, target] where files.fileExists(atPath: path.path) {
            let info = try path.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            try require(info.isDirectory == true && info.isSymbolicLink == false, "Invalid profile directory")
        }
        let data = try snapshot()
        let prefs = try preferences()
        guard !data.isEmpty || !prefs.isEmpty else { return }
        let existing = defaults.persistentDomain(forName: targetID) ?? [:]
        try require((existing.isEmpty && !finish) || NSDictionary(dictionary: existing).isEqual(to: prefs),
                    "Preferences differ in \(targetID)")
        if !finish && !data.isEmpty && !files.fileExists(atPath: target.path) {
            let stage = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try files.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? files.removeItem(at: stage) }
            for (path, bytes) in data {
                let file = stage.appendingPathComponent(path)
                try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try bytes.write(to: file, options: .withoutOverwriting)
            }
            try files.moveItem(at: stage, to: target)
        }
        for (path, bytes) in data {
            let file = target.appendingPathComponent(path)
            try require(file.resolvingSymlinksInPath().path == file.path, "Refusing a redirected target file")
            let actual = try Data(contentsOf: file)
            try require(actual == bytes, "Target differs in \(targetID), keeping the original")
        }
        if !finish && existing.isEmpty && !prefs.isEmpty {
            defaults.setPersistentDomain(prefs, forName: targetID)
            try require(CFPreferencesSynchronize(targetID as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost),
                        "Cannot save preferences")
        }
        let actual = defaults.persistentDomain(forName: targetID) ?? [:]
        try require(NSDictionary(dictionary: actual).isEqual(to: prefs), "Preference verification failed")
        if finish {
            try ensureClosed()
            let latest = try snapshot()
            let latestPreferences = try preferences()
            try require(latest == data && NSDictionary(dictionary: latestPreferences).isEqual(to: prefs),
                        "Profile changed during verification")
            try retirePreferences(sourceID)
            if !data.isEmpty { try files.removeItem(at: source) }
        }
        print("\(targetID) \(data.count) files, \(prefs.count) preferences verified")
    }

    func ensureClosed() throws {
        for id in [sourceID, targetID] {
            try require(NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty,
                        "Quit both versions of Mistty first")
        }
    }
}

// A real round trip, with unique temporary domains and no access to installed profiles.
@MainActor func testConversion() throws {
    let nonce = UUID().uuidString
    let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(nonce)
    let profile = Profile(root: root, sourceID: "test.retired." + nonce, targetID: "test.new." + nonce)
    defer {
        for id in [profile.sourceID, profile.targetID] { try? retirePreferences(id) }
        try? files.removeItem(at: root)
    }
    try files.createDirectory(at: profile.source.appendingPathComponent("Settings"), withIntermediateDirectories: true)
    let text = "font-family = Menlo\nfont-size = 18\n"
    let source = profile.source.appendingPathComponent("config.ghostty")
    try Data(text.utf8).write(to: source)
    let input: [String: Any] = ["layers": [["source": source.path, "text": text]], "values": ["font-size": "19"]]
    let record: [String: Any] = ["schema": 1, "revision": nonce, "current": input, "previous": input]
    let settings = "Settings/settings.json"
    try JSONSerialization.data(withJSONObject: record).write(to: profile.source.appendingPathComponent(settings))
    defaults.setPersistentDomain(["NSWindow Frame cghostty-settings": "200"], forName: profile.sourceID)
    try profile.migrate(finish: false)
    try profile.migrate(finish: false)
    let file = profile.target.appendingPathComponent(settings)
    let expected = try Data(contentsOf: file)
    guard let decoded = String(data: expected, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
    try require(!decoded.contains(profile.sourceID) && decoded.contains("config.mistty")
                && decoded.contains("Menlo") && decoded.contains("previous"), "Layer conversion failed")
    try Data("changed".utf8).write(to: file)
    var refused = false
    do { try profile.migrate(finish: true) } catch { refused = true }
    try require(refused && files.fileExists(atPath: source.path), "Conflict protection failed")
    try expected.write(to: file)
    try profile.migrate(finish: true)
    try require(!files.fileExists(atPath: profile.source.path), "Source still exists")
    try require(defaults.persistentDomain(forName: profile.targetID)?["NSWindow Frame mistty-settings"] as? String == "200",
                "Preference conversion failed")
}

do {
    let args = Array(CommandLine.arguments.dropFirst())
    if args == ["--self-test"] {
        try testConversion()
        exit(0)
    }
    try require(args.count == 2 && ["--stage", "--finish"].contains(args[0]),
                "Usage: swift -swift-version 6 Scripts/MigrateProfile.swift --stage|--finish /path/to/previous.app")
    let bundle = Bundle(url: URL(fileURLWithPath: args[1]))
    guard let id = bundle?.bundleIdentifier, id.hasSuffix(".cghostty"),
          id.dropLast("cghostty".count) == destination.dropLast("mistty".count) else {
        throw CocoaError(.fileReadInvalidFileName)
    }
    let profiles = ["", ".debug"].map { Profile(root: support, sourceID: id + $0, targetID: destination + $0) }
    for profile in profiles { try profile.ensureClosed() }
    for profile in profiles { try profile.migrate(finish: args[0] == "--finish") }
} catch {
    FileHandle.standardError.write(Data("Migration stopped. \(error.localizedDescription)\n".utf8))
    exit(1)
}
