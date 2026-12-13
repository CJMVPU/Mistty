import Darwin
import Foundation

/// Resolves the shell and working directory for a new terminal from the same
/// environment that was captured when the application or CLI initialized.
nonisolated enum ConfigurationLaunch {
    typealias Bytes = [UInt8]
    enum Directory: Int32 { case automatic, home, inherit, path }

    static func bytes(_ string: UnsafePointer<CChar>?) -> Bytes? {
        string.map { Array(UnsafeRawBufferPointer(start: $0, count: strlen($0))) }
    }

    enum ExpansionError: Int, Error { case homeTooLong = -2, pathTooLong = -3 }

    static func expand(_ path: Bytes, home: () -> Bytes, limit: Int) throws(ExpansionError) -> Bytes? {
        guard path.starts(with: [126, 47]) else { return nil }
        let base = home()
        guard base.count <= limit else { throw .homeTooLong }
        guard path.count - 1 <= limit - base.count else { throw .pathTooLong }
        return base + path.dropFirst()
    }

    static func home(_ environment: Bytes?) -> Bytes {
        environment ?? Array(FileManager.default.homeDirectoryForCurrentUser.path.utf8)
    }

    struct Origin: OptionSet {
        let rawValue: UInt8
        static let desktop = Self(rawValue: 1)
        static let terminal = Self(rawValue: 2)
        static let arguments = Self(rawValue: 4)
        static let hasCommand = Self(rawValue: 8)
        static let lookup = Self(rawValue: 16)
        var cli: Bool { !contains(.desktop) && !intersection([.terminal, .arguments]).isEmpty }
    }

    enum ShellSource: UInt8 { case unchanged, configured, environment, account, missing }

    struct Defaults {
        var directory: Directory
        var path: Bytes?
        var shell: Bytes?
        var shellSource: ShellSource = .unchanged
        var accountHome = false
    }

    static func resolve(_ requested: Directory, path: Bytes?, origin: Origin,
                        shell: () -> Bytes?, account: () -> (shell: Bytes?, home: Bytes?)) -> Defaults {
        var result = Defaults(directory: requested == .automatic ? (origin.cli ? .inherit : .home) : requested, path: path)
        let hasCommand = origin.contains(.hasCommand)
        guard origin.contains(.lookup) && (!hasCommand || result.directory == .home) else { return result }
        if hasCommand {
            result.shellSource = .configured
        } else if origin.cli, let environmentShell = shell() {
            result.shell = environmentShell
            result.shellSource = .environment
        }
        if (!hasCommand && result.shell == nil) || result.directory == .home {
            let user = account()
            if !hasCommand && result.shell == nil {
                result.shell = user.shell
                result.shellSource = user.shell == nil ? .missing : .account
            }
            if result.directory == .home {
                result.accountHome = user.home != nil
                result.path = user.home
                result.directory = user.home == nil ? .inherit : .path
            }
        }
        return result
    }
}

nonisolated struct ConfigDirectory: Equatable {
    var kind = ConfigurationLaunch.Directory.automatic
    var path: [UInt8]?

    mutating func assign(_ bytes: UnsafeBufferPointer<UInt8>) -> OptionAssignment {
        if bytes.isEmpty { self = .init(); return .success }
        let value = bytes.drop(while: \.isConfigWhitespace).dropLast(while: \.isConfigWhitespace)
        guard !value.isEmpty else { return .valueRequired }
        let bare = value.count >= 2 && value.first == 34 && value.last == 34 ? value.dropFirst().dropLast() : value
        if bare.elementsEqual("home".utf8) { self = .init(kind: .home) } else if bare.elementsEqual("inherit".utf8) { self = .init(kind: .inherit) } else { self = .init(kind: .path, path: Array(bare)) }
        return .success
    }

    var spelling: [UInt8] {
        switch kind {
        case .path: path ?? []
        case .home: Array("home".utf8)
        case .inherit: Array("inherit".utf8)
        case .automatic: []
        }
    }
}

private extension UInt8 {
    nonisolated var isConfigWhitespace: Bool { self == 32 || (9...13).contains(self) }
}

private extension Slice where Base == UnsafeBufferPointer<UInt8> {
    nonisolated func dropLast(while predicate: (UInt8) -> Bool) -> Self {
        var end = endIndex
        while startIndex < end && predicate(self[end - 1]) { end -= 1 }
        return self[..<end]
    }
}

nonisolated func configurationCommandRanges(_ bytes: UnsafeBufferPointer<UInt8>) -> (direct: Bool, ranges: [Range<Int>])? {
    var start = 0
    var end = bytes.count
    while start < end && bytes[start] == 32 { start += 1 }
    while end > start && bytes[end - 1] == 32 { end -= 1 }
    let trimmed = bytes[start..<end]
    let direct = trimmed.starts(with: "direct:".utf8)
    if direct { start += 7 } else if trimmed.starts(with: "shell:".utf8) { start += 6 }
    guard start < end else { return nil }
    while start < end && bytes[start] == 32 { start += 1 }
    if !direct { return (false, [start..<end]) }
    var words: [Range<Int>] = []
    while start < end {
        var next = start
        while next < end && bytes[next] != 32 { next += 1 }
        words.append(start..<next)
        start = next
        while start < end && bytes[start] == 32 { start += 1 }
    }
    return (true, words)
}
