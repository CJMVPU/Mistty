import Darwin
import Foundation
import MachO
import Synchronization

/// The bundle and standalone binaries carry the same terminfo sentinel.
nonisolated enum AppResources {
    // File-system paths and inherited environment values may contain non-UTF-8 bytes.
    private final class Path: @unchecked Sendable {
        let string: UnsafePointer<CChar>
        let count: Int

        init?(copying value: UnsafePointer<CChar>) {
            guard let copy = strdup(value) else { return nil }
            string = UnsafePointer(copy)
            count = strlen(copy)
        }

        deinit { free(UnsafeMutablePointer(mutating: string)) }
    }

    private enum Resolution: Sendable {
        case found(Path), missing, failure(Int32)

        static func copying(_ value: UnsafePointer<CChar>) -> Self {
            Path(copying: value).map(Self.found) ?? .failure(ENOMEM)
        }
    }

    private static let cache = Mutex<Resolution?>(nil)

    private static var resolution: Resolution {
        cache.withLock { cached in
            if let cached { return cached }
            let value = discover()
            if case .failure = value { return value }
            cached = value
            return value
        }
    }

    static var pathBytes: UnsafeBufferPointer<UInt8>? {
        guard case .found(let path) = resolution else { return nil }
        let bytes = UnsafeRawPointer(path.string).assumingMemoryBound(to: UInt8.self)
        return UnsafeBufferPointer(start: bytes, count: path.count)
    }

    static var directory: URL? {
        guard case .found(let path) = resolution else { return nil }
        return URL(fileURLWithFileSystemRepresentation: path.string, isDirectory: true, relativeTo: nil)
    }

    fileprivate static func borrow(_ output: UnsafeMutablePointer<UnsafePointer<CChar>?>) -> Int32 {
        switch resolution {
        case .found(let path):
            output.pointee = path.string
            return 0
        case .missing:
            output.pointee = nil
            return 0
        case .failure(let error):
            output.pointee = nil
            return error
        }
    }

    private static func environment() -> Resolution? {
        guard let value = getenv("MISTTY_RESOURCES_DIR") ?? getenv("CGHOSTTY_RESOURCES_DIR"), value.pointee != 0 else { return nil }
        return .copying(value)
    }

    private static func discover() -> Resolution {
#if !DEBUG
        if let value = environment() { return value }
#endif
        let capacity = Int(PATH_MAX) + 1
        return withUnsafeTemporaryAllocation(of: CChar.self, capacity: capacity) { executable in
            var count = UInt32(capacity)
            guard _NSGetExecutablePath(executable.baseAddress!, &count) == 0 else { return .missing }
            return withUnsafeTemporaryAllocation(of: CChar.self, capacity: capacity) { buffer in
                let path = buffer.baseAddress!
                while realpath(executable.baseAddress!, path) == nil {
                    if errno != EINTR { return .missing }
                }
                if let result = bundled(path) { return result }
#if DEBUG
                if let value = environment() { return value }
#endif
                return .missing
            }
        }
    }

    private static func bundled(_ path: UnsafeMutablePointer<CChar>) -> Resolution? {
        var length = strlen(path)
        while length > 1 {
            while length > 1 && path[length - 1] != 47 { length -= 1 }
            if length > 1 { length -= 1 }
            if let result = candidate(path, parent: length, subdirectory: "/Contents/Resources") { return result }
            if let result = candidate(path, parent: length, subdirectory: "/share") { return result }
        }
        return nil
    }

    private static func candidate(_ path: UnsafeMutablePointer<CChar>, parent: Int, subdirectory: StaticString) -> Resolution? {
        let sentinel: StaticString = "/terminfo/78/xterm-ghostty"
        let end = parent + subdirectory.utf8CodeUnitCount
        guard end + sentinel.utf8CodeUnitCount <= Int(PATH_MAX) else { return .failure(ENOSPC) }
        memcpy(path + parent, subdirectory.utf8Start, subdirectory.utf8CodeUnitCount)
        memcpy(path + end, sentinel.utf8Start, sentinel.utf8CodeUnitCount + 1)
        while access(path, F_OK) != 0 {
            if errno != EINTR { return nil }
        }

        let name: StaticString = "/mistty"
        memcpy(path + end, name.utf8Start, name.utf8CodeUnitCount + 1)
        return .copying(path)
    }
}

extension ProcessInfo {
    nonisolated func misttyVariable(_ key: String) -> String? {
        let values = environment
        return values["MISTTY_" + key] ?? values["CGHOSTTY_" + key]
    }
}
