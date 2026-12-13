import Darwin

/// Resolve config-file entries in declaration order. Loading a source may append
/// more entries or reset the list, so the next index is queried after every file.
nonisolated enum ConfigurationIncludes {
    struct Entry { let path: [UInt8]; let optional: Bool }
    enum Failure: Int32, Error { case callback = 1, read, outOfMemory, systemResources, accessDenied, unexpected }
    typealias Visit = (Entry, UnsafeBufferPointer<UInt8>) -> Bool

    static func load(next: (Int) -> Entry?, visit: Visit, report: ([UInt8]) -> Bool) throws(Failure) {
        var seen = Set<[UInt8]>()
        var index = 0
        while let entry = next(index) {
            index += 1
            guard !entry.path.isEmpty else { continue }
            if !seen.insert(entry.path).inserted {
                guard report(Array("config-file ".utf8) + entry.path + ": cycle detected".utf8) else { throw .callback }
                continue
            }
            try read(entry, visit: visit, report: report)
        }
    }

    private static func read(_ entry: Entry, visit: Visit, report: ([UInt8]) -> Bool) throws(Failure) {
        let fd: Int32
        do {
            fd = try entry.path.withUnsafeBufferPointer { try ConfigurationFile.open($0, allowEmpty: true) }
        } catch let reason as ConfigurationFile.Failure {
            let message: [UInt8]
            switch reason {
            case .open(let code):
                if entry.optional && (code == ENOENT || code == ESRCH) { return }
                message = Array("error opening config-file ".utf8) + entry.path + ": error.".utf8 + ConfigurationFile.openError(code).utf8
            case .kind(let mode):
                message = Array("config-file ".utf8) + entry.path + ": not reading because file type is ".utf8 + ConfigurationFile.kind(mode).utf8
            case .stat(ENOMEM): throw .systemResources
            case .stat(EACCES): throw .accessDenied
            case .stat, .empty: throw .unexpected
            }
            guard report(message) else { throw .callback }
            return
        } catch { throw .unexpected }
        defer { close(fd) }
        var accepted = false
        let error = ConfigurationFile.snapshot(fd) { bytes in accepted = visit(entry, bytes) }
        guard error == 0 else { throw error == ENOMEM ? .outOfMemory : .read }
        guard accepted else { throw .callback }
    }
}
