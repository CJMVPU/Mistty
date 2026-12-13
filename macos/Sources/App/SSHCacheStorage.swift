import Darwin
import Foundation

/// Local metadata shared by the SSH installer and the cache-management command.
nonisolated struct SSHCacheStorage {
    struct Entry {
        let timestamp: Int64
        let version: Data
    }

    struct Failure: Error {
        let code: Int32
        static let invalid = Self(code: -1)
        static let tooLarge = Self(code: -2)
        static let read = Self(code: -3)
        var name: String {
            switch code {
            case -1: "InvalidCacheKey"
            case -2: "StreamTooLong"
            case -3: "ReadFailed"
            case EACCES: "AccessDenied"
            case EPERM: "PermissionDenied"
            case ENOENT: "FileNotFound"
            case ENOTDIR: "NotDir"
            case EISDIR: "IsDir"
            case EAGAIN: "CacheLocked"
            case ENOSPC: "NoSpaceLeft"
            case EROFS: "ReadOnlyFileSystem"
            case ENAMETOOLONG: "NameTooLong"
            case ELOOP: "SymLinkLoop"
            case EMFILE: "ProcessFdQuotaExceeded"
            case ENFILE: "SystemFdQuotaExceeded"
            default: "Unexpected"
            }
        }
    }

    let path: String
    private var directory: String { (path as NSString).deletingLastPathComponent }
    private static let limit = 512 * 1024

    static var current: Self {
        let env = ProcessInfo.processInfo.environment
        let base = env["XDG_STATE_HOME"].flatMap { $0.isEmpty ? nil : $0 }
            ?? ((env["HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.path) as NSString).appendingPathComponent(".local/state")
        let current = (base as NSString).appendingPathComponent("mistty/ssh_cache")
        let legacy = (base as NSString).appendingPathComponent("cghostty/ssh_cache")
        let files = FileManager.default
        return Self(path: !files.fileExists(atPath: current) && files.fileExists(atPath: legacy) ? legacy : current)
    }

    static func valid(_ key: String) -> Bool {
        let parts = key.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2, let host = parts.last, !host.isEmpty else { return false }
        func alphanumeric(_ c: UInt8) -> Bool { (65...90).contains(c) || (97...122).contains(c) || (48...57).contains(c) }
        if parts.count == 2 {
            let user = parts[0].utf8
            guard (1...64).contains(user.count), user.allSatisfy({ alphanumeric($0) || [45, 46, 95].contains($0) }) else { return false }
        }
        if host.contains(":") {
            guard !host.contains("%"), !host.utf8.contains(0) else { return false }
            var address = in6_addr()
            return String(host).withCString { inet_pton(AF_INET6, $0, &address) == 1 }
        }
        let name = host.last == "." ? host.dropLast() : host
        return !name.isEmpty && name.utf8.count <= 255 && name.split(separator: ".", omittingEmptySubsequences: false).allSatisfy {
            let bytes = $0.utf8
            guard let first = bytes.first, let last = bytes.last else { return false }
            return bytes.count <= 63 && alphanumeric(first) && alphanumeric(last) && bytes.allSatisfy { alphanumeric($0) || $0 == 45 }
        }
    }

    func list() throws -> [Data: Entry] {
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ENOENT { return [:] }
            throw Failure(code: errno)
        }
        defer { close(fd) }
        return try readEntries(fd)
    }

    func contains(_ key: String, version: Data) throws -> Bool {
        guard Self.valid(key) else { throw Failure.invalid }
        return try list()[Data(key.utf8)]?.version == version
    }

    func add(_ key: String, version: Data, timestamp: Int64) throws {
        guard Self.valid(key) else { throw Failure.invalid }
        _ = try update(create: true) { entries in
            entries[Data(key.utf8)] = Entry(timestamp: timestamp, version: version)
            return 1
        }
    }

    func remove(_ key: String) throws -> Bool {
        guard Self.valid(key) else { throw Failure.invalid }
        return try update(create: false) { $0.removeValue(forKey: Data(key.utf8)) == nil ? 0 : 1 } > 0
    }

    func prune(seconds: UInt64, now: Int64) throws -> Int {
        try update(create: false) { entries in
            let before = entries.count
            entries = entries.filter { _, entry in
                guard entry.timestamp < now else { return true }
                return UInt64(bitPattern: now) &- UInt64(bitPattern: entry.timestamp) <= seconds
            }
            return before - entries.count
        }
    }

    func clear() throws {
        try withDirectoryLock(create: false) {
            guard unlink(path) == 0 || errno == ENOENT else {
                // Darwin returns EPERM when unlink is given a directory.
                var info = stat()
                let failure = errno
                if lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR { throw Failure(code: EISDIR) }
                throw Failure(code: failure)
            }
        }
    }

    /// Writers lock a stable directory inode because replacing the file changes its inode.
    private func withDirectoryLock(create: Bool, _ body: () throws -> Void) throws {
        if create {
            do {
                try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            } catch let error as NSError {
                let posix = error.userInfo[NSUnderlyingErrorKey] as? NSError
                throw Failure(code: Int32(posix?.code ?? Int(EACCES)))
            }
        }
        let dir = open(directory, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard dir >= 0 else {
            if !create && errno == ENOENT { return }
            throw Failure(code: errno)
        }
        defer { close(dir) }
        var result: Int32
        repeat { result = flock(dir, LOCK_EX) } while result < 0 && errno == EINTR
        guard result == 0 else { throw Failure(code: errno) }
        try body()
    }

    private func update(create: Bool, _ change: (inout [Data: Entry]) -> Int) throws -> Int {
        var result = 0
        try withDirectoryLock(create: create) {
            let fd = open(path, O_RDWR | O_CLOEXEC)
            defer { if fd >= 0 { close(fd) } }
            var entries: [Data: Entry] = [:]
            if fd >= 0 {
                guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw Failure(code: EAGAIN) }
                if !create {
                    var metadata = stat()
                    guard fstat(fd, &metadata) == 0 else { throw Failure(code: errno) }
                    if metadata.st_mode & 0o777 != 0o600, fchmod(fd, 0o600) != 0 { throw Failure(code: errno) }
                }
                entries = try readEntries(fd)
            } else {
                guard errno == ENOENT else { throw Failure(code: errno) }
                guard create else { return }
            }
            result = change(&entries)
            try replace(entries)
        }
        return result
    }

    private func readEntries(_ fd: Int32) throws -> [Data: Entry] {
        var bytes = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let size = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress!, $0.count) }
            if size < 0 && errno == EINTR { continue }
            guard size >= 0 else { throw Failure.read }
            if size == 0 { break }
            guard bytes.count + size < Self.limit else { throw Failure.tooLarge }
            bytes.append(contentsOf: buffer.prefix(size))
        }
        var entries: [Data: Entry] = [:]
        let whitespace: Set<UInt8> = [9, 13, 32]
        for line in bytes.split(separator: 10) {
            guard let first = line.firstIndex(where: { !whitespace.contains($0) }),
                  let last = line.lastIndex(where: { !whitespace.contains($0) }) else { continue }
            let fields = line[first...last].split(separator: 124)
            guard fields.count >= 2 else { continue }
            let numeric = fields[1]
            let digits = numeric.first == 43 || numeric.first == 45 ? numeric.dropFirst() : numeric[...]
            guard !digits.isEmpty, digits.first != 95, digits.last != 95,
                  let text = String(bytes: numeric.filter { $0 != 95 }, encoding: .utf8), let stamp = Int64(text) else { continue }
            let key = Data(fields[0])
            if let existing = entries[key], existing.timestamp >= stamp { continue }
            entries[key] = Entry(timestamp: stamp, version: fields.count > 2 ? Data(fields[2]) : Data("xterm-ghostty".utf8))
        }
        return entries
    }

    private func replace(_ entries: [Data: Entry]) throws {
        var temporary = Array((path + ".XXXXXX").utf8CString)
        let fd = mkstemp(&temporary)
        guard fd >= 0 else { throw Failure(code: errno) }
        defer { close(fd); unlink(temporary) }
        var bytes = Data()
        for (key, entry) in entries {
            bytes.append(key)
            bytes.append(contentsOf: "|\(entry.timestamp)|".utf8)
            bytes.append(entry.version)
            bytes.append(10)
        }
        try bytes.withUnsafeBytes { source in
            var written = 0
            while written < source.count {
                let size = Darwin.write(fd, source.baseAddress! + written, source.count - written)
                if size < 0 && errno == EINTR { continue }
                guard size > 0 else { throw Failure(code: errno) }
                written += size
            }
        }
        guard fchmod(fd, 0o600) == 0, rename(temporary, path) == 0 else { throw Failure(code: errno) }
    }
}
