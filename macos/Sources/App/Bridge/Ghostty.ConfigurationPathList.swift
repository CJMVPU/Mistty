import Darwin
import Foundation
import GhosttyKit

/// Paths own their original filesystem bytes. Immutable entries may be shared by
/// clones, with a stable nul-terminated borrow for the renderer and include reader.
nonisolated final class ConfigurationPathList {
    struct Entry {
        let storage: NSData
        let optional: Bool
        var bytes: UnsafeBufferPointer<UInt8> {
            .init(start: storage.bytes.assumingMemoryBound(to: UInt8.self), count: storage.length - 1)
        }
        init(_ bytes: some Collection<UInt8>, optional: Bool) {
            storage = Data(Array(bytes) + [0]) as NSData
            self.optional = optional
        }
    }

    var entries: [Entry]
    init(_ entries: [Entry] = []) { self.entries = entries }

    static func borrow(_ pointer: UnsafeMutableRawPointer) -> ConfigurationPathList {
        Unmanaged<ConfigurationPathList>.fromOpaque(pointer).takeUnretainedValue()
    }

    static func set(_ value: UnsafeBufferPointer<UInt8>, multiple: Bool, into slot: UnsafeMutablePointer<ghostty_config_paths_s>) {
        if value.isEmpty {
            if let old = slot.pointee.owner { releaseConfigurationPaths(old) }
            slot.pointee.owner = nil
            return
        }
        let optional = value.first == 63
        var path = value.dropFirst(optional ? 1 : 0)
        if path.count >= 2, path.first == 34, path.last == 34 { path = path.dropFirst().dropLast() }
        guard !path.isEmpty else { return }
        let entry = Entry(path, optional: optional)
        if let address = slot.pointee.owner {
            let list = borrow(address)
            if multiple { list.entries.append(entry) } else { list.entries = [entry] }
        } else {
            slot.pointee.owner = Unmanaged.passRetained(ConfigurationPathList([entry])).toOpaque()
        }
    }

    static func lexical(_ bytes: [UInt8]) -> [UInt8] {
        var parts: [ArraySlice<UInt8>] = []
        for part in bytes.split(separator: 47) {
            if part.elementsEqual(".".utf8) { continue }
            if part.elementsEqual("..".utf8) { if !parts.isEmpty { parts.removeLast() } } else { parts.append(part) }
        }
        return [47] + parts.joined(separator: [47])
    }

    private static func resolve(_ path: UnsafeBufferPointer<UInt8>, relativeTo directory: Int32) -> ([UInt8]?, Int32) {
        guard !path.contains(0) else { return (nil, EINVAL) }
        guard path.count < Int(PATH_MAX) else { return (nil, ENAMETOOLONG) }
        // Entries are nul-terminated and immutable for the duration of this borrow.
        let pointer = UnsafeRawPointer(path.baseAddress!).assumingMemoryBound(to: CChar.self)
        var fd: Int32
        repeat { fd = openat(directory, pointer, O_RDONLY | O_NONBLOCK | O_CLOEXEC) } while fd < 0 && errno == EINTR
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
    func expand(_ base: UnsafeBufferPointer<UInt8>, diagnose: ([UInt8]) -> Bool) -> Int32 {
        var directory: Int32 = -1
        defer { if directory >= 0 { close(directory) } }
        for index in entries.indices {
            let entry = entries[index]
            let bytes = entry.bytes
            guard !bytes.isEmpty && bytes.first != 47 else { continue }
            func reject(_ context: String, _ name: String) -> Bool {
                guard diagnose(Array(context.utf8) + bytes + (": error." + name).utf8) else { return false }
                entries[index] = Entry([], optional: false)
                return true
            }
            if bytes.starts(with: [126, 47]) {
                do {
                    if let home = try ConfigurationLaunch.expand(Array(bytes), home: { ConfigurationLaunch.home(ConfigurationLaunch.bytes(getenv("HOME"))) },
                                                                 limit: Int(PATH_MAX)) {
                        entries[index] = Entry(home, optional: entry.optional)
                    }
                } catch {
                    guard reject("error expanding home directory for path ", error == .homeTooLong ? "HomeDetectionFailed" : "BufferTooSmall") else { return -1 }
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
                guard reject("error resolving file path ", ConfigurationFile.openError(failure)) else { return -1 }
            }
        }
        return 0
    }
}

nonisolated func releaseConfigurationPaths(_ address: UnsafeMutableRawPointer) {
    Unmanaged<ConfigurationPathList>.fromOpaque(address).release()
}

nonisolated func getConfigurationPath(_ address: UnsafeMutableRawPointer, _ index: Int, _ out: UnsafeMutablePointer<ghostty_config_path_entry_s>) -> Bool {
    let list = ConfigurationPathList.borrow(address)
    guard list.entries.indices.contains(index) else { return false }
    let entry = list.entries[index]
    out.pointee = .init(bytes: entry.bytes.baseAddress, count: entry.bytes.count, optional: entry.optional)
    return true
}

nonisolated func equalConfigurationPaths(_ left: UnsafeMutableRawPointer?, _ right: UnsafeMutableRawPointer?) -> Bool {
    if left == right { return true }
    guard let left, let right else { return false }
    return ConfigurationPathList.borrow(left).entries.elementsEqual(ConfigurationPathList.borrow(right).entries) {
        $0.optional == $1.optional && $0.bytes.elementsEqual($1.bytes)
    }
}

nonisolated func expandConfigurationPaths(_ slot: UnsafeMutablePointer<ghostty_config_paths_s>, _ base: UnsafePointer<UInt8>, _ count: Int,
                                          _ diagnostics: UnsafeMutablePointer<ghostty_config_diagnostics_s>) -> Int32 {
    guard let owner = slot.pointee.owner else { return 0 }
    return ConfigurationPathList.borrow(owner).expand(.init(start: base, count: count)) { bytes in
        bytes.withUnsafeBytes { message in
            var item = ghostty_diagnostic_s()
            item.detail = message.bindMemory(to: CChar.self).baseAddress
            item.detail_len = message.count
            return diagnostics.pointee.append(item)
        }
    }
}
