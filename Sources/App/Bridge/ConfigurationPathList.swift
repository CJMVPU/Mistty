import Darwin

/// Keep filesystem bytes verbatim. Only POSIX calls need a terminator.
nonisolated struct ConfigurationPathList: Equatable {
    struct Entry: Equatable {
        let bytes: [UInt8]
        let optional: Bool

        init(_ bytes: some Collection<UInt8>, optional: Bool) {
            self.bytes = Array(bytes)
            self.optional = optional
        }
    }

    var entries: [Entry]
    init(_ entries: [Entry] = []) { self.entries = entries }

    static func set(_ value: UnsafeBufferPointer<UInt8>, multiple: Bool, into slot: inout ConfigurationPathList?) {
        if value.isEmpty { slot = nil; return }
        let optional = value.first == 63
        var path = value.dropFirst(optional ? 1 : 0)
        if path.count >= 2, path.first == 34, path.last == 34 { path = path.dropFirst().dropLast() }
        guard !path.isEmpty else { return }
        let entry = Entry(path, optional: optional)
        if multiple, slot != nil { slot?.entries.append(entry) } else { slot = ConfigurationPathList([entry]) }
    }

    static func lexical(_ bytes: [UInt8]) -> [UInt8] {
        var parts: [ArraySlice<UInt8>] = []
        for part in bytes.split(separator: 47) {
            if part.elementsEqual(".".utf8) { continue }
            if part.elementsEqual("..".utf8) { if !parts.isEmpty { parts.removeLast() } } else { parts.append(part) }
        }
        return [47] + parts.joined(separator: [47])
    }

    private static func resolve(_ path: [UInt8], relativeTo directory: Int32) -> ([UInt8]?, Int32) {
        guard !path.contains(0) else { return (nil, EINVAL) }
        guard path.count < Int(PATH_MAX) else { return (nil, ENAMETOOLONG) }
        let fd = (path.map { CChar(bitPattern: $0) } + [0]).withUnsafeBufferPointer { name in
            var result: Int32
            repeat { result = openat(directory, name.baseAddress!, O_RDONLY | O_NONBLOCK | O_CLOEXEC) } while result < 0 && errno == EINTR
            return result
        }
        guard fd >= 0 else { return (nil, errno) }
        defer { close(fd) }
        return withUnsafeTemporaryAllocation(of: CChar.self, capacity: Int(PATH_MAX)) { buffer in
            let destination = buffer.baseAddress!
            var result: Int32
            repeat { result = fcntl(fd, F_GETPATH, destination) } while result < 0 && errno == EINTR
            if result < 0 {
                switch errno {
                case EBADF: return (nil, ENOENT)
                case ENOSPC, ERANGE: return (nil, ENAMETOOLONG)
                default: return (nil, errno)
                }
            }
            return (Array(UnsafeRawBufferPointer(start: destination, count: strnlen(destination, buffer.count))), 0)
        }
    }

    /// Writes diagnostics in declaration order, clearing an unresolvable path so replay skips it.
    mutating func expand(_ base: UnsafeBufferPointer<UInt8>, diagnose: ([UInt8]) -> Void) -> Int32 {
        var directory: Int32 = -1
        defer { if directory >= 0 { close(directory) } }
        for index in entries.indices {
            let entry = entries[index]
            let bytes = entry.bytes
            guard !bytes.isEmpty && bytes.first != 47 else { continue }
            func reject(_ context: String, _ name: String) {
                diagnose(Array(context.utf8) + bytes + (": error." + name).utf8)
                entries[index] = Entry([], optional: false)
            }
            if bytes.starts(with: [126, 47]) {
                do {
                    if let home = try ConfigurationLaunch.expand(bytes, home: { ConfigurationLaunch.home(ConfigurationLaunch.bytes(getenv("HOME"))) },
                                                                 limit: Int(PATH_MAX)) {
                        entries[index] = Entry(home, optional: entry.optional)
                    }
                } catch {
                    reject("error expanding home directory for path ", error == .homeTooLong ? "HomeDetectionFailed" : "BufferTooSmall")
                }
                continue
            }
            if directory < 0 {
                guard !base.contains(0) else { return EINVAL }
                guard base.count < Int(PATH_MAX) else { return ENAMETOOLONG }
                directory = (Array(base) + [0]).withUnsafeBytes { raw in
                    var fd: Int32
                    repeat { fd = open(raw.baseAddress!.assumingMemoryBound(to: CChar.self), O_RDONLY | O_DIRECTORY | O_CLOEXEC) } while fd < 0 && errno == EINTR
                    return fd
                }
                if directory < 0 { return errno }
            }
            let (canonical, failure) = Self.resolve(bytes, relativeTo: directory)
            if let canonical {
                entries[index] = Entry(canonical, optional: entry.optional)
            } else if failure == ENOENT || failure == ESRCH {
                entries[index] = Entry(Self.lexical(Array(base) + [47] + bytes), optional: entry.optional)
            } else {
                reject("error resolving file path ", ConfigurationFile.openError(failure))
            }
        }
        return 0
    }
}
