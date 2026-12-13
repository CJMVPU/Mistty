import Darwin

/// Captured at surface creation, prepared before fork, and subsequently
/// accessed only by the session's serial writer. Bytes remain stable until
/// the writer asks for the next chunk.
nonisolated final class SessionInput: @unchecked Sendable {
    static let chunkSize = 64 * 1024
    static let fileLimit = 10 * 1024 * 1024

    private final class Bytes {
        let address: UnsafeMutableRawPointer
        let count: Int

        init?(_ source: UnsafeRawBufferPointer) {
            guard let storage = malloc(source.count + 1) else { return nil }
            if let base = source.baseAddress { memcpy(storage, base, source.count) }
            storage.storeBytes(of: UInt8(0), toByteOffset: source.count, as: UInt8.self)
            address = storage
            count = source.count
        }

        deinit { free(address) }
    }

    private final class File {
        let fd: Int32
        init(_ fd: Int32) { self.fd = fd }
        deinit { Darwin.close(fd) }
    }

    enum Read {
        case bytes(UnsafeRawBufferPointer)
        case wait(Int32)
        case end
        case failure(Int32)
    }

    private enum Source {
        case literal(Bytes)
        case path(Bytes)
        case file(File)
    }

    private var sources: [Source] = []
    private var index = 0
    private var fileOffset = 0
    private var buffer: UnsafeMutableRawPointer?

    func append(_ bytes: UnsafeRawBufferPointer, isPath: Bool) -> Bool {
        guard let copy = Bytes(bytes) else { return false }
        sources.append(isPath ? .path(copy) : .literal(copy))
        return true
    }

    /// Returns ENOENT for the configuration's input-not-found diagnostic.
    func prepare() -> Int32 {
        for index in sources.indices {
            guard case .path(let path) = sources[index] else { continue }
            guard memchr(path.address, 0, path.count) == nil else { return ENOENT }
            let fd = open(path.address.assumingMemoryBound(to: CChar.self), O_RDONLY | O_CLOEXEC)
            guard fd >= 0 else { return ENOENT }
            let file = File(fd)
            var info = stat()
            let flags = fcntl(fd, F_GETFL)
            guard fstat(fd, &info) == 0, flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { return errno }
            if info.st_mode & S_IFMT == S_IFREG && info.st_size > Self.fileLimit { return EFBIG }
            sources[index] = .file(file)
        }
        return 0
    }

    func next() -> Read {
        while index < sources.count {
            switch sources[index] {
            case .path: return .failure(EINVAL)
            case .literal(let bytes):
                index += 1
                if bytes.count > 0 { return .bytes(UnsafeRawBufferPointer(start: bytes.address, count: bytes.count)) }
            case .file(let file):
                if buffer == nil { buffer = malloc(Self.chunkSize) }
                guard let buffer else { return .failure(ENOMEM) }
                let remaining = Self.fileLimit - fileOffset
                let count = Darwin.read(file.fd, buffer, min(Self.chunkSize, remaining + 1))
                if count > 0 {
                    guard count <= remaining else { return .failure(EFBIG) }
                    fileOffset += count
                    return .bytes(UnsafeRawBufferPointer(start: buffer, count: count))
                }
                if count == 0 { index += 1; fileOffset = 0; continue }
                let code = errno
                if code == EAGAIN { return .wait(file.fd) }
                if code != EINTR { return .failure(code) }
            }
        }
        return .end
    }

    deinit { free(buffer) }
}
