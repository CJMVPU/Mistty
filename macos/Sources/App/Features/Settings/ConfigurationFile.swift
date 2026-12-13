import Darwin
import Foundation

nonisolated enum ConfigurationFile {
    enum Failure: Error { case open(Int32), stat(Int32), kind(mode_t), empty }

    /// O_NONBLOCK also lets us identify a named pipe without waiting for a writer.
    static func open(_ path: UnsafeBufferPointer<UInt8>, allowEmpty: Bool) throws(Failure) -> Int32 {
        guard let bytes = path.baseAddress, memchr(bytes, 0, path.count) == nil else { throw .open(EINVAL) }
        guard path.count < Int(PATH_MAX) else { throw .open(ENAMETOOLONG) }
        let (fd, error) = withUnsafeTemporaryAllocation(of: CChar.self, capacity: path.count + 1) { storage in
            let name = storage.baseAddress!
            memcpy(name, bytes, path.count)
            name[path.count] = 0
            var fd: Int32
            repeat { fd = Darwin.open(name, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOCTTY) } while fd < 0 && errno == EINTR
            return (fd, fd < 0 ? errno : 0)
        }
        guard fd >= 0 else { throw .open(error) }
        var transferred = false
        defer { if !transferred { close(fd) } }
        var info = Darwin.stat()
        while fstat(fd, &info) != 0 { if errno != EINTR { throw .stat(errno) } }
        let kind = info.st_mode & S_IFMT
        guard kind == S_IFREG else { throw .kind(kind) }
        guard allowEmpty || info.st_size > 0 else { throw .empty }
        guard fcntl(fd, F_SETFL, 0) == 0 else { throw .open(errno) }
        transferred = true
        return fd
    }

    static func kind(_ mode: mode_t) -> String {
        switch mode {
        case S_IFBLK: "block_device"
        case S_IFCHR: "character_device"
        case S_IFDIR: "directory"
        case S_IFIFO: "named_pipe"
        case S_IFLNK: "sym_link"
        case S_IFSOCK: "unix_domain_socket"
        case S_IFWHT: "whiteout"
        default: "unknown"
        }
    }

    /// Names in persisted/replayed diagnostics follow the original loader.
    static func openError(_ code: Int32) -> String {
        switch code {
        case EINVAL, EILSEQ: "BadPathName"
        case EACCES: "AccessDenied"
        case EFBIG, EOVERFLOW: "FileTooBig"
        case EISDIR: "IsDir"
        case ELOOP: "SymLinkLoop"
        case EMFILE: "ProcessFdQuotaExceeded"
        case ENAMETOOLONG: "NameTooLong"
        case ENFILE: "SystemFdQuotaExceeded"
        case ENODEV, ENXIO: "NoDevice"
        case ENOENT, ESRCH: "FileNotFound"
        case ENOMEM: "SystemResources"
        case ENOSPC: "NoSpaceLeft"
        case ENOTDIR: "NotDir"
        case EPERM: "PermissionDenied"
        case EEXIST: "PathAlreadyExists"
        case EBUSY: "DeviceBusy"
        case EOPNOTSUPP: "FileLocksUnsupported"
        case EAGAIN: "WouldBlock"
        case ETXTBSY: "FileBusy"
        case EROFS: "ReadOnlyFileSystem"
        default: "Unexpected"
        }
    }

    /// Preserve the exact bytes even when the file changes size after opening.
    static func snapshot(_ fd: Int32, consume: (UnsafeBufferPointer<UInt8>) -> Void) -> Int32 {
        var info = stat()
        let estimate = fstat(fd, &info) == 0 ? max(0, min(info.st_size, 4 * 1024 * 1024)) : 0
        var capacity = max(4096, Int(estimate) + 1)
        guard var storage = malloc(capacity) else { return ENOMEM }
        defer { free(storage) }
        var used = 0
        while true {
            if used == capacity {
                guard capacity <= Int.max / 2, let grown = realloc(storage, capacity * 2) else { return ENOMEM }
                storage = grown
                capacity *= 2
            }
            let count = read(fd, storage + used, min(capacity - used, 256 * 1024))
            if count > 0 { used += count; continue }
            if count < 0 {
                if errno == EINTR { continue }
                return errno
            }
            consume(.init(start: UnsafePointer(storage.assumingMemoryBound(to: UInt8.self)), count: used))
            return 0
        }
    }
}

nonisolated extension ConfigurationFile {
    enum LoadResult: Int32 { case success, missing, empty, failed, notFile, outOfMemory, readFailed, pathUnavailable }

    /// A missing default file is an empty configuration. An explicit source
    /// reports failure to its caller. Never reopen a descriptor after stat.
    static func load(_ path: UnsafeBufferPointer<UInt8>, isDefault: Bool,
                     consume: (UnsafeBufferPointer<UInt8>) -> Void, diagnose: ([UInt8]) -> Void) -> LoadResult {
        let fd: Int32
        do {
            fd = try open(path, allowEmpty: false)
        } catch {
            let result: LoadResult
            let reason: String
            switch error {
            case .open(ENOENT): return isDefault ? .success : .missing
            case .empty: return isDefault ? .success : .empty
            case .kind: (result, reason) = (.notFile, "NotAFile")
            default: (result, reason) = (.failed, "FileOpenFailed")
            }
            guard isDefault else { return result }
            diagnose(Array("unable to read user configuration ".utf8) + path + ": error.".utf8 + reason.utf8)
            return .success
        }
        defer { close(fd) }
        switch snapshot(fd, consume: consume) {
        case 0: return .success
        case ENOMEM: return .outOfMemory
        default: return .readFailed
        }
    }
}

nonisolated extension ConfigurationFile {
    static let maximumRecordBytes = 16 * 1024 * 1024
    enum RecordError: Error { case tooLong }

    /// Both application settings and the CLI read the same bounded record.
    static func record(at url: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maximumRecordBytes + 1) ?? Data()
        guard data.count <= maximumRecordBytes else { throw RecordError.tooLong }
        return data
    }

    enum UserSource: UInt8 { case record, legacy, diagnostic }

    /// A present but unreadable settings record suppresses legacy fallback.
    /// The caller parses the captured bytes without looking up either path again.
    static func loadUserSources(settings: URL?, legacy: () -> URL?,
                                consume: (UserSource, UnsafeBufferPointer<UInt8>, UnsafeBufferPointer<UInt8>) -> Void) -> LoadResult {
        func diagnostic(_ message: [UInt8]) {
            message.withUnsafeBufferPointer { consume(.diagnostic, .init(start: nil, count: 0), $0) }
        }
        guard let settings else {
            diagnostic(Array("unable to read application settings: error.AppleAPIFailed".utf8))
            return .success
        }
        do {
            let data = try record(at: settings)
            Array(settings.path.utf8).withUnsafeBufferPointer { path in
                data.withUnsafeBytes { consume(.record, path, $0.bindMemory(to: UInt8.self)) }
            }
            return .success
        } catch is RecordError {
            diagnostic(Array("unable to read application settings: error.StreamTooLong".utf8))
            return .success
        } catch {
            let error = error as NSError
            let underlying = (error.userInfo[NSUnderlyingErrorKey] as? NSError) ?? error
            if !(error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError) &&
                !(underlying.domain == NSPOSIXErrorDomain && underlying.code == Int(ENOENT)) {
                let reason = underlying.domain == NSPOSIXErrorDomain ? openError(Int32(underlying.code)) : "ReadFailed"
                diagnostic(Array("unable to read application settings: error.".utf8) + reason.utf8)
                return .success
            }
        }
        guard let legacy = legacy() else { return .pathUnavailable }
        return Array(legacy.path.utf8).withUnsafeBufferPointer { path in
            load(path, isDefault: true) { consume(.legacy, path, $0) } diagnose: { diagnostic($0) }
        }
    }
}
