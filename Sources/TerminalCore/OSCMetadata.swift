import Darwin

// Headless consumers observe the raw OSC payload. The surface accepts local
// directories and supplies a directory title until the shell sends its own.
nonisolated extension OSCMetadata {
    enum Field: UInt8 { case title, directory }

    enum Outcome: UInt8 { case success, ignoredURI, outOfMemory, ignoredTitle, truncated, titleStorageFailure }

    func apply(_ field: Field, bytes: UnsafePointer<UInt8>, count: Int) -> Outcome {
        guard explicit_title != nil else {
            let length = min(count, field == .title ? 1024 : 4096)
            guard buffers.pointee.store(field, bytes, length) else { return .outOfMemory }
            notify(context, field.rawValue, bytes, length)
            return count == length ? .success : .truncated
        }

        if field == .title {
            return surfaceTitle(bytes, count)
        }
        if count == 0 {
            _ = buffers.pointee.store(.directory, bytes, 0)
            if !explicit_title.pointee { _ = surfaceTitle(bytes, 0) }
            notify(context, Field.directory.rawValue, bytes, 0)
            return .success
        }

        let raw = Self.starts(bytes, count, with: "kitty-shell-cwd://")
        guard raw || Self.starts(bytes, count, with: "file://") else { return .ignoredURI }
        return applyDirectoryURI(.init(start: bytes, count: count), literal: raw)
    }

    private func applyDirectoryURI(_ bytes: UnsafeBufferPointer<UInt8>, literal: Bool) -> Outcome {
        let prefix: StaticString = literal ? "kitty-shell-cwd://" : "file://"
        let suffix = bytes[prefix.utf8CodeUnitCount...]
        let pathStart = suffix.firstIndex { $0 == 47 || $0 == 63 || $0 == 35 } ?? bytes.endIndex
        let authority = suffix[..<pathStart]
        let hostStart = authority.firstIndex(of: 64).map { $0 + 1 } ?? authority.startIndex
        let hostPort = authority[hostStart...]
        guard let first = hostPort.first, first != 93 else { return .ignoredURI }
        var hostEnd = hostPort.endIndex
        if first == 91 {
            guard let close = hostPort.lastIndex(of: 93) else { return .ignoredURI }
            hostEnd = close + 1
        }
        if let colon = hostPort.lastIndex(of: 58), first != 91 || colon >= hostEnd {
            guard Self.validPort(hostPort[(colon + 1)...]) else { return .ignoredURI }
            hostEnd = min(hostEnd, colon)
        }
        let host = UnsafeBufferPointer(rebasing: hostPort[..<hostEnd])
        guard !host.isEmpty else { return .ignoredURI }
        let local = Self.withDecodedBytes(host) { address, length in
            isLocalOSC7Host(address, length) ? Outcome.success : .ignoredURI
        }
        guard local == .success else { return local }

        let path = bytes[pathStart...]
        if literal { return surfaceDirectory(bytes.baseAddress! + pathStart, path.count) }
        let end = path.firstIndex { $0 == 63 || $0 == 35 } ?? path.endIndex
        return Self.withDecodedBytes(.init(rebasing: path[..<end]), surfaceDirectory)
    }

    private static func validPort(_ text: Slice<UnsafeBufferPointer<UInt8>>) -> Bool {
        let signed = text.first == 43 || text.first == 45
        let digits = text.dropFirst(signed ? 1 : 0)
        guard !digits.isEmpty, digits.first != 95, digits.last != 95 else { return false }
        var value = 0
        for byte in digits where byte != 95 {
            guard (48...57).contains(byte) else { return false }
            value = value * 10 + Int(byte - 48)
            if value > 65535 { return false }
        }
        return text.first != 45 || value == 0
    }

    private static func withDecodedBytes(_ bytes: UnsafeBufferPointer<UInt8>,
                                         _ consume: (UnsafePointer<UInt8>, Int) -> Outcome) -> Outcome {
        let source = bytes.baseAddress!
        guard let first = bytes.firstIndex(of: 37) else { return consume(source, bytes.count) }
        guard let allocation = malloc(bytes.count) else { return .outOfMemory }
        defer { free(allocation) }
        let output = allocation.bindMemory(to: UInt8.self, capacity: bytes.count)
        output.initialize(from: source, count: first)
        var read = first
        var written = first
        while read < bytes.count {
            if bytes[read] == 37, read + 2 < bytes.count,
               let byte = percentByte(bytes[read + 1], bytes[read + 2]) {
                output[written] = byte
                read += 3
            } else {
                output[written] = bytes[read]
                read += 1
            }
            written += 1
        }
        return consume(output, written)
    }

    private static func percentByte(_ high: UInt8, _ low: UInt8) -> UInt8? {
        func digit(_ byte: UInt8) -> UInt8? {
            switch byte {
            case 48...57: byte - 48
            case 65...70: byte - 55
            case 97...102: byte - 87
            default: nil
            }
        }
        guard let last = digit(low) else { return nil }
        // Preserve signed two-byte escapes accepted by the terminal URI parser.
        if high == 43 { return last }
        if high == 45 { return last == 0 ? 0 : nil }
        return digit(high).map { $0 << 4 | last }
    }

    private func surfaceDirectory(_ path: UnsafePointer<UInt8>, _ count: Int) -> Outcome {
        guard buffers.pointee.store(.directory, path, count) else { return .outOfMemory }
        notify(context, Field.directory.rawValue, path, count)
        if !explicit_title.pointee {
            let outcome = surfaceTitle(path, count)
            explicit_title.pointee = false
            return outcome
        }
        return .success
    }

    private func surfaceTitle(_ bytes: UnsafePointer<UInt8>, _ count: Int) -> Outcome {
        guard count < 256 else { return .ignoredTitle }
        // Deliver the surface title even if its independent terminal copy fails.
        let stored = buffers.pointee.store(.title, bytes, count)
        if count == 0 {
            let pwd = buffers.pointee.directory
            if pwd.length > 0, pwd.length < 256 {
                notify(context, Field.title.rawValue, pwd.bytes, pwd.length)
            } else {
                notify(context, Field.title.rawValue, bytes, 0)
            }
            explicit_title.pointee = false
        } else {
            explicit_title.pointee = true
            notify(context, Field.title.rawValue, bytes, count)
        }
        return stored ? .success : .titleStorageFailure
    }

    private static func starts(_ bytes: UnsafePointer<UInt8>, _ count: Int, with prefix: StaticString) -> Bool {
        count >= prefix.utf8CodeUnitCount && memcmp(bytes, prefix.utf8Start, prefix.utf8CodeUnitCount) == 0
    }
}

private nonisolated func isLocalOSC7Host(_ host: UnsafePointer<UInt8>, _ count: Int) -> Bool {
    if count == 9, memcmp(host, "localhost", 9) == 0 { return true }
    return withUnsafeTemporaryAllocation(of: CChar.self, capacity: Int(MAXHOSTNAMELEN)) { buffer in
        let address = buffer.baseAddress!
        guard gethostname(address, buffer.count) == 0 else { return false }
        return count == strnlen(address, buffer.count) && memcmp(host, address, count) == 0
    }
}
