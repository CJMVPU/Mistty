import Darwin

// Paths are POSIX byte sequences. Resolve a descriptor only after opening it,
// and never follow a replacement symlink to validate the previous descriptor.
nonisolated struct KittyImageSource {
    enum Status: UInt8 {
        case success, invalid, unsupported, outside, name, dimensions, allocation

        var message: StaticString? {
            switch self {
            case .success: nil
            case .invalid: "EINVAL: invalid data"
            case .unsupported: "EINVAL: unsupported medium"
            case .outside: "EINVAL: temporary file not in temp dir"
            case .name: "EINVAL: temporary file not named correctly"
            case .dimensions: "EINVAL: dimensions too large"
            case .allocation: "ENOMEM: out of memory"
            }
        }
    }

    let command: KittyTransmission
    let buffer: KittyImageBuffer

    static func validName(_ bytes: UnsafeBufferPointer<UInt8>, maximum: Int) -> Bool {
        bytes.count >= 2 && bytes.count <= maximum && bytes[0] == 47 && !bytes.dropFirst().contains { $0 == 47 || $0 == 0 }
    }

    static func inside(_ directory: UnsafeBufferPointer<UInt8>, path: UnsafeBufferPointer<UInt8>) -> Bool {
        !directory.isEmpty && path.starts(with: directory) &&
            (path.count == directory.count || directory.last == 47 || path[directory.count] == 47)
    }

    static func sharedRange(_ command: KittyTransmission, size: Int, output: inout Range<Int>) -> Status {
        let width = Int(command.width), height = Int(command.height)
        let depth: Int
        switch KittyResidentImage.Format(rawValue: command.format) {
        case .rgb: depth = 3
        case .rgba: depth = 4
        case .grayAlpha: depth = 2
        case .gray: depth = 1
        case .png: depth = 0
        case nil: return .invalid
        }
        if depth != 0 && (command.width > KittyImageLimits.dimensionLimit || command.height > KittyImageLimits.dimensionLimit) {
            return .dimensions
        }
        let start = Int(command.offset)
        guard start <= size else { return .invalid }
        let available = size - start
        let inferred = depth != 0 && command.compression == 0 ? width * height * depth : available
        let count = command.size == 0 ? inferred : Int(command.size)
        guard count <= KittyImageLimits.byteLimit && count <= available else { return .invalid }
        output = start..<(start + count)
        return .success
    }

    func read(_ bytes: UnsafeBufferPointer<UInt8>, policy: KittyInputPolicy) -> Status {
        switch command.medium {
        case 1 where policy.file, 2 where policy.temporary_directory != nil, 3 where policy.shared_memory: break
        default: return .unsupported
        }
        guard !bytes.isEmpty, bytes.count < Int(MAXPATHLEN), !bytes.contains(0) else { return .invalid }
        if command.medium == 3 && !Self.validName(bytes, maximum: Int(NAME_MAX)) { return .invalid }
        var path = bytes.map { CChar(bitPattern: $0) }
        path.append(0)
        return path.withUnsafeBufferPointer { name in
            if command.medium == 3 { return shared(name.baseAddress!) }
            return file(name.baseAddress!, policy: policy)
        }
    }

    private func append(_ bytes: UnsafeBufferPointer<UInt8>) -> Status {
        switch buffer.append(bytes) {
        case KittyImageResult.ok: .success
        case KittyImageResult.outOfMemory: .allocation
        default: .invalid
        }
    }

    private func shared(_ path: UnsafePointer<CChar>) -> Status {
        let fd = openKittySharedMemory(path)
        guard fd >= 0 else { return .invalid }
        defer {
            _ = shm_unlink(path)
            _ = close(fd)
        }
        var info = stat()
        guard fstat(fd, &info) == 0, let size = Int(exactly: info.st_size), size > 0 else { return .invalid }
        var range = 0..<0
        let result = Self.sharedRange(command, size: size, output: &range)
        guard result == .success else { return result }
        guard !range.isEmpty else { return .success }
        let aligned = range.lowerBound / Int(getpagesize()) * Int(getpagesize())
        let length = range.upperBound - aligned
        guard let base = mmap(nil, length, PROT_READ, MAP_SHARED, fd, off_t(aligned)), base != MAP_FAILED else { return .invalid }
        defer { _ = munmap(base, length) }
        let first = base.advanced(by: range.lowerBound - aligned).assumingMemoryBound(to: UInt8.self)
        return append(.init(start: first, count: range.count))
    }

    static func openedPath(_ fd: Int32) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
        let result = bytes.withUnsafeMutableBytes { storage -> Int32 in
            var status: Int32
            repeat { status = fcntl(fd, F_GETPATH, storage.baseAddress!) } while status < 0 && errno == EINTR
            return status
        }
        guard result >= 0, let end = bytes.firstIndex(of: 0), end > 0 else { return nil }
        bytes.removeSubrange(end...)
        guard !bytes.starts(with: "/proc/".utf8), !bytes.starts(with: "/sys/".utf8),
              !bytes.starts(with: "/dev/".utf8) || bytes.starts(with: "/dev/shm/".utf8) else { return nil }
        return bytes
    }

    private func isTemporary(_ name: [UInt8], policy: KittyInputPolicy) -> Bool {
        guard let directory = policy.temporary_directory, policy.temporary_length < Int(MAXPATHLEN) else { return false }
        let configured = UnsafeBufferPointer(start: directory, count: policy.temporary_length)
        return name.withUnsafeBufferPointer { path in
            if Self.inside(configured, path: path) { return true }
            if ["/tmp", "/dev/shm"].contains(where: { value in
                Array(value.utf8).withUnsafeBufferPointer { Self.inside($0, path: path) }
            }) { return true }
            guard !configured.isEmpty, !configured.contains(0) else { return false }
            var original = configured.map { CChar(bitPattern: $0) }
            original.append(0)
            guard let resolved = realpath(original, nil) else { return false }
            defer { free(resolved) }
            let bytes = UnsafeRawPointer(resolved).assumingMemoryBound(to: UInt8.self)
            return Self.inside(.init(start: bytes, count: strlen(resolved)), path: path)
        }
    }

    private func file(_ path: UnsafePointer<CChar>, policy: KittyInputPolicy) -> Status {
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return .invalid }
        defer { _ = close(fd) }
        var info = stat()
        guard let name = Self.openedPath(fd), fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return .invalid }
        let temporary = command.medium == 2
        if temporary {
            guard isTemporary(name, policy: policy) else { return .outside }
            let marker = "tty-graphics-protocol".utf8
            guard name.indices.contains(where: { name[$0...].starts(with: marker) }) else { return .name }
        }
        defer {
            if temporary {
                var target = name.map { CChar(bitPattern: $0) }
                target.append(0)
                var current = stat()
                if lstat(target, &current) == 0, current.st_dev == info.st_dev, current.st_ino == info.st_ino {
                    _ = unlink(target)
                }
            }
        }
        let requested = Int(command.size)
        guard requested <= KittyImageLimits.byteLimit else { return .invalid }
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 16384) { scratch in
            var offset = off_t(command.offset)
            var remaining = requested
            repeat {
                let count = requested == 0 ? scratch.count : min(remaining, scratch.count)
                let got = pread(fd, scratch.baseAddress!, count, offset)
                if got < 0 && errno == EINTR { continue }
                guard got >= 0 else { return .invalid }
                if got == 0 { return requested == 0 ? .success : .invalid }
                let status = append(.init(start: scratch.baseAddress, count: got))
                guard status == .success else { return status }
                offset += off_t(got)
                if requested != 0 { remaining -= got }
            } while requested == 0 || remaining > 0
            return .success
        }
    }
}
