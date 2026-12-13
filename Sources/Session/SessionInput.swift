import Darwin

/// Captured at surface creation, prepared before fork, and subsequently
/// accessed only by the session's serial writer. Bytes remain stable until
/// the writer asks for the next chunk.
nonisolated final class SessionInput: @unchecked Sendable {
    static let chunkSize = 64 * 1024
    static let fileLimit = 10 * 1024 * 1024

    private final class File {
        let fd: Int32
        init(_ fd: Int32) { self.fd = fd }
        deinit { Darwin.close(fd) }
    }

    enum Read {
        case literal([UInt8])
        case bytes(UnsafeRawBufferPointer)
        case wait(Int32)
        case end
        case failure(Int32)
    }

    private enum Source {
        case literal([UInt8])
        case path([UInt8])
        case file(File)
    }

    private var sources: [Source] = []
    private var index = 0
    private var fileOffset = 0
    private var buffer: UnsafeMutableRawPointer?

    init(_ entries: [ConfigInput] = [], initialInput: String? = nil) {
        if let initialInput {
            sources = [.literal(Array(initialInput.utf8))]
        } else {
            sources = entries.map { $0.path ? .path($0.bytes) : .literal($0.bytes) }
        }
    }

    /// Returns ENOENT for the configuration's input-not-found diagnostic.
    func prepare() -> Int32 {
        for index in sources.indices {
            guard case .path(let path) = sources[index] else { continue }
            guard !path.contains(0) else { return ENOENT }
            var terminated = path.map { CChar(bitPattern: $0) }
            terminated.append(0)
            let fd = terminated.withUnsafeBufferPointer { open($0.baseAddress!, O_RDONLY | O_CLOEXEC) }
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
                if !bytes.isEmpty { return .literal(bytes) }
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
