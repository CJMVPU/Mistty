import Darwin

/// Configure the byte-oriented environment in insertion order. Existing keys retain
/// their position when a shell, user override, or the configured directory replaces them.
nonisolated final class SessionEnvironment {
    typealias Field = [UInt8]
    // A surface supplies unique, stable byte slices for the duration of prepare().
    // Most keys and values travel directly from those slices into execve's block.
    private enum Storage: Hashable {
        case borrowed(UnsafeBufferPointer<UInt8>)
        case owned(Field)

        init(_ field: SessionBytes) {
            self = .borrowed(UnsafeBufferPointer(start: field.bytes, count: field.count))
        }
        init(_ name: StaticString) {
            self = .borrowed(UnsafeBufferPointer(start: name.utf8Start, count: name.utf8CodeUnitCount))
        }
        var count: Int {
            switch self {
            case .borrowed(let buffer): buffer.count
            case .owned(let field): field.count
            }
        }
        func withBytes<R>(_ body: (UnsafeBufferPointer<UInt8>) -> R) -> R {
            switch self {
            case .borrowed(let buffer): body(buffer)
            case .owned(let field): field.withUnsafeBufferPointer(body)
            }
        }
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.count == rhs.count && lhs.withBytes { a in rhs.withBytes { a.elementsEqual($0) } }
        }
        func hash(into hasher: inout Hasher) {
            withBytes { hasher.combine(bytes: UnsafeRawBufferPointer($0)) }
        }
    }
    private struct Entry {
        let key: Storage
        var value: Storage
    }
    private var indices: [Storage: Int] = [:]
    private var entries: [Entry] = []

    /// Spawn preparation borrows the process block until execve's independent copy is built.
    func inherit(_ block: UnsafePointer<UnsafePointer<CChar>?>?, surfaceID: UInt64, launchd: Bool) {
        if var cursor = block {
            while let entry = cursor.pointee {
                cursor += 1
                let bytes = UnsafeRawPointer(entry).assumingMemoryBound(to: UInt8.self)
                let line = UnsafeBufferPointer(start: bytes, count: strlen(entry))
                guard let split = line.firstIndex(of: 61) else { continue }
                set(.borrowed(.init(rebasing: line[..<split])), .borrowed(.init(rebasing: line[(split + 1)...])))
            }
        }
        if indices[Storage("__XCODE_BUILT_PRODUCTS_DIR_PATHS")] != nil {
            let xcodeKeys: [StaticString] = ["__XCODE_BUILT_PRODUCTS_DIR_PATHS", "__XPC_DYLD_LIBRARY_PATH", "DYLD_FRAMEWORK_PATH",
                                             "DYLD_INSERT_LIBRARIES", "DYLD_LIBRARY_PATH", "LD_LIBRARY_PATH", "SECURITYSESSIONID", "XPC_SERVICE_NAME"]
            for key in xcodeKeys { remove(key) }
        }
        if launchd || (get("MISTTY_MAC_LAUNCH_SOURCE") ?? get("CGHOSTTY_MAC_LAUNCH_SOURCE")) == Array("app".utf8) { remove("LANGUAGE") }
        remove("MISTTY_MAC_LAUNCH_SOURCE")
        remove("CGHOSTTY_MAC_LAUNCH_SOURCE")
        remove("MISTTY_LOG")
        remove("CGHOSTTY_LOG")
        let digits = String(surfaceID, radix: 16)
        set("GHOSTTY_SURFACE_ID", Array(("0x" + String(repeating: "0", count: 16 - digits.count) + digits).utf8))
    }

    private func set(_ key: Storage, _ value: Storage) {
        if let index = indices[key] {
            entries[index].value = value
        } else {
            indices[key] = entries.count
            entries.append(Entry(key: key, value: value))
        }
    }

    func set(_ name: StaticString, _ value: Field) { set(Storage(name), .owned(value)) }
    func get(_ name: StaticString) -> Field? {
        indices[Storage(name)].map { entries[$0].value.withBytes { Array($0) } }
    }

    func remove(_ name: StaticString, ordered: Bool = true) {
        guard let index = indices.removeValue(forKey: Storage(name)) else { return }
        if ordered {
            entries.remove(at: index)
            for offset in index..<entries.count { indices[entries[offset].key] = offset }
        } else {
            entries.swapAt(index, entries.count - 1)
            entries.removeLast()
            if index < entries.count { indices[entries[index].key] = index }
        }
    }

    enum Failure: Error { case pathLength, optionsLength, home, allocation }

    func configure(_ request: SessionCommandConfig) throws {
        let resources = request.resources.value
        let colon = UInt8(ascii: ":")
        set("TERM", resources == nil ? Array("xterm-256color".utf8) : request.terminal.value!)
        set("COLORTERM", Array("truecolor".utf8))
        set("TERM_PROGRAM", Array("mistty".utf8))
        set("TERM_PROGRAM_VERSION", request.version.value!)

        if let binary = request.binary.value {
            let path = get("PATH") ?? []
            set("MISTTY_BIN_DIR", binary)
            set("CGHOSTTY_BIN_DIR", binary)
            if !path.split(separator: colon).contains(binary[...]) {
                set("PATH", path.isEmpty ? binary : path + [colon] + binary)
            }
        }
        guard let resources else { return }
        set("MISTTY_RESOURCES_DIR", resources)
        set("CGHOSTTY_RESOURCES_DIR", resources)
        let slash = UInt8(ascii: "/")
        var end = resources.count
        while end > 1 && resources[end - 1] == slash { end -= 1 }
        let parent = resources[..<end].lastIndex(of: slash).map { Array(resources.prefix(max(1, $0))) } ?? []
        let terminfo = parent + "/terminfo".utf8
        guard terminfo.count <= PATH_MAX else { throw Failure.pathLength }
        set("TERMINFO", terminfo)
        let dataDir = resources + "/..".utf8
        if dataDir.count <= PATH_MAX {
            let existing = get("XDG_DATA_DIRS") ?? Array("/usr/local/share:/usr/share".utf8)
            set("XDG_DATA_DIRS", existing.isEmpty ? dataDir : existing + [colon] + dataDir)
        }
        let manDir = resources + "/../man".utf8
        if manDir.count <= PATH_MAX { set("MANPATH", (get("MANPATH") ?? []) + [colon] + manDir) }
    }

    func features(_ flags: UInt8, blink: Bool) {
        let features = [(0, blink ? "cursor:blink" : "cursor:steady"), (5, "path"), (3, "ssh-env"),
                        (4, "ssh-terminfo"), (1, "sudo"), (2, "title")]
        let enabled = features.compactMap { flags & (1 << $0.0) != 0 ? $0.1 : nil }.joined(separator: ",")
        if !enabled.isEmpty { set("GHOSTTY_SHELL_FEATURES", Field(enabled.utf8)) }
    }

    func prepare(_ request: SessionCommandConfig) throws -> PreparedCommand {
        if request.surfaceID != 0 {
            inherit(request.processEnvironment, surfaceID: request.surfaceID, launchd: getppid() == 1)
        }
        try configure(request)
        remove("VTE_VERSION")
        features(request.features, blink: request.blink)
        let arguments = SessionArguments(request)
        let result = try integrate(request, arguments: arguments)
        for item in request.overrides { set(Storage(item.key), Storage(item.value)) }
        for (key, value) in request.surfaceEnvironment {
            set(.owned(Array(key.utf8.prefix { $0 != 0 })), .owned(Array(value.utf8.prefix { $0 != 0 })))
        }
        if request.compatibility {
            set("MISTTY_CLAUDE_COMPATIBILITY", [49])
            set("CGHOSTTY_CLAUDE_COMPATIBILITY", [49])
        } else {
            remove("MISTTY_CLAUDE_COMPATIBILITY")
            remove("CGHOSTTY_CLAUDE_COMPATIBILITY")
        }
        if let cwd = request.cwd.value { set("PWD", cwd) }
        return try pack(request, arguments: arguments, integration: result)
    }

    // execve's pointer table and its NUL-terminated KEY=value strings share one allocation.
    func pack(_ request: SessionCommandConfig, arguments: SessionArguments,
              integration: (shell: Int32, command: Field?)) throws -> PreparedCommand {
        let prefix = (entries.count + 1) * MemoryLayout<UnsafePointer<CChar>?>.stride
        let size = entries.reduce(prefix) { $0 + $1.key.count + $1.value.count + 2 }
        guard let storage = malloc(size) else { throw Failure.allocation }
        let pointers = storage.bindMemory(to: UnsafePointer<CChar>?.self, capacity: entries.count + 1)
        var output = storage + prefix
        func append(_ bytes: Storage) {
            bytes.withBytes { buffer in
                if let base = buffer.baseAddress { output.copyMemory(from: base, byteCount: bytes.count) }
            }
            output += bytes.count
        }
        func append(_ byte: UInt8) {
            output.storeBytes(of: byte, as: UInt8.self)
            output += 1
        }
        for (index, entry) in entries.enumerated() {
            (pointers + index).initialize(to: UnsafeRawPointer(output).assumingMemoryBound(to: CChar.self))
            append(entry.key)
            append(61)
            append(entry.value)
            append(0)
        }
        (pointers + entries.count).initialize(to: nil)
        var result = PreparedCommand()
        result.envp = UnsafePointer(pointers)
        let invocation = integration.command.map { SessionArguments(values: [$0], expression: true) } ?? arguments
        do {
            try invocation.store(in: &result, cwd: request.cwd.value)
        } catch {
            free(storage)
            throw error
        }
        return result
    }
}
