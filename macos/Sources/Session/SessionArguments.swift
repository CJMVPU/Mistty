import Darwin

// Borrowed config slices remain byte-exact, including non-UTF-8 data.
nonisolated struct SessionBytes {
    var bytes: UnsafePointer<UInt8>?
    var count = 0
    var value: [UInt8]? { bytes.map { Array(UnsafeBufferPointer(start: $0, count: count)) } }
}

nonisolated struct SessionCommandConfig {
    var surfaceID: UInt64 = 0
    var processEnvironment: UnsafePointer<UnsafePointer<CChar>?>?
    var overrides: [(key: SessionBytes, value: SessionBytes)] = []
    var surfaceEnvironment: [String: String] = [:]
    var arguments: [SessionBytes] = []
    var resources = SessionBytes()
    var terminal = SessionBytes()
    var binary = SessionBytes()
    var version = SessionBytes()
    var cwd = SessionBytes()
    var expression = SessionBytes()
    var shell: Int32 = 0
    var features: UInt8 = 0
    var blink = false
    var compatibility = false
}

// argv and envp own independent blocks. The directory and display borrow from argv.
nonisolated struct PreparedCommand {
    var argv: UnsafePointer<UnsafePointer<CChar>?>?
    var envp: UnsafePointer<UnsafePointer<CChar>?>?
    var cwd = SessionBytes()
    var display = SessionBytes()
    var shellExpression = false
}

nonisolated struct SessionSpawn {
    var argv: UnsafePointer<UnsafePointer<CChar>?>?
    var envp: UnsafePointer<UnsafePointer<CChar>?>?
    var cwd: UnsafePointer<CChar>?
    var searchPath: UnsafePointer<CChar>?
    var shellExpression = false
    var size = winsize()
}

/// The configured expression is kept verbatim for login. Shell integration
/// examines its tokens only to decide whether to inject and possibly rewrite it.
nonisolated struct SessionArguments {
    typealias Bytes = [UInt8]
    let values: [Bytes]
    let expression: Bool

    init(_ request: SessionCommandConfig) {
        if let shell = request.expression.value {
            self.init(values: [shell], expression: true)
        } else {
            self.init(values: request.arguments.map { $0.value ?? [] },
                      expression: false)
        }
    }

    init(values: [Bytes], expression: Bool) {
        self.values = values
        self.expression = expression
    }

    var integrationTokens: [Bytes] {
        // Direct argv already has boundaries. The native shell recognizes a
        // C-string terminator even if the stored configuration has more bytes.
        guard expression else { return values.map { Array($0.prefix(while: { $0 != 0 })) } }
        let source = values[0].prefix(while: { $0 != 0 })
        var result: [Bytes] = []
        var index = source.startIndex
        func whitespace(_ byte: UInt8) -> Bool { byte == 32 || byte == 9 || byte == 10 || byte == 13 }
        while index < source.endIndex {
            if whitespace(source[index]) { index += 1; continue }
            var value: Bytes = []
            var quoted = false
            while index < source.endIndex {
                let start = index
                while index < source.endIndex, source[index] == 92 { index += 1 }
                let slashes = index - start
                if index < source.endIndex, source[index] == 34 {
                    value += repeatElement(92, count: slashes / 2)
                    if slashes.isMultiple(of: 2) { quoted.toggle() } else { value.append(34) }
                    index += 1
                } else {
                    value += repeatElement(92, count: slashes)
                    guard index < source.endIndex, quoted || !whitespace(source[index]) else { break }
                    value.append(source[index])
                    index += 1
                }
            }
            result.append(value)
        }
        return result
    }

    // The environment can be freed as soon as fork returns. The command and
    // directory use their own allocation so exit diagnostics survive that point.
    func store(in result: inout PreparedCommand, cwd: Bytes?) throws {
        let prefix = MemoryLayout<UnsafePointer<CChar>?>.stride * (values.count + 1)
        let strings = values.reduce(0) { $0 + $1.count + 1 }
        let display = values.count == 1 ? 0 : max(0, strings - 1)
        guard let block = malloc(prefix + strings + display + (cwd.map { $0.count + 1 } ?? 0)) else {
            // A failed command copy with no cwd still permits the /bin/sh rescue path.
            if cwd != nil { throw SessionEnvironment.Failure.allocation }
            return
        }
        let args = block.bindMemory(to: UnsafePointer<CChar>?.self, capacity: values.count + 1)
        result.argv = UnsafePointer(args)
        result.shellExpression = expression
        var output = block + prefix
        func write(_ bytes: Bytes) {
            bytes.withUnsafeBytes { if let base = $0.baseAddress { output.copyMemory(from: base, byteCount: $0.count) } }
            output += bytes.count
            output.storeBytes(of: UInt8(0), as: UInt8.self)
            output += 1
        }
        for (index, value) in values.enumerated() {
            (args + index).initialize(to: UnsafeRawPointer(output).assumingMemoryBound(to: CChar.self))
            write(value)
        }
        (args + values.count).initialize(to: nil)

        let count = max(0, strings - 1)
        let start = values.count == 1 ? block + prefix : output
        result.display = .init(bytes: UnsafeRawPointer(start).assumingMemoryBound(to: UInt8.self), count: count)
        if display > 0 {
            output.copyMemory(from: block + prefix, byteCount: display)
            for value in values.dropLast() {
                output += value.count
                output.storeBytes(of: UInt8(ascii: " "), as: UInt8.self)
                output += 1
            }
            output = start + display
        }
        if let cwd {
            result.cwd = .init(bytes: UnsafeRawPointer(output).assumingMemoryBound(to: UInt8.self), count: cwd.count)
            write(cwd)
        }
    }
}

/// Owns the execve pointer blocks. PTY startup consumes the environment on the
/// worker queue, while exit reporting may borrow the command until teardown.
nonisolated final class SessionCommand: @unchecked Sendable {
    private var prepared: PreparedCommand

    init(_ request: SessionCommandConfig) throws {
        prepared = try SessionEnvironment().prepare(request)
    }

    var display: SessionBytes { prepared.display }

    func launch(on worker: SessionWorker, startup: SessionWorker.Startup) throws(SessionRuntime.StartupError) {
        defer {
            free(UnsafeMutableRawPointer(mutating: prepared.envp))
            prepared.envp = nil
        }
        var request = SessionSpawn()
        request.envp = prepared.envp
        request.argv = prepared.argv
        request.cwd = prepared.cwd.bytes.map { UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self) }
        request.shellExpression = prepared.shellExpression
        request.size = startup.size
        let fallback: StaticString = "/usr/local/bin:/bin/:/usr/bin"
        request.searchPath = getenv("PATH").map { UnsafePointer($0) }
            ?? UnsafeRawPointer(fallback.utf8Start).assumingMemoryBound(to: CChar.self)
        // A failed argv allocation can still launch the account shell.
        var empty: UnsafePointer<CChar>?
        try withUnsafePointer(to: &empty) { (rescue) throws(SessionRuntime.StartupError) in
            if request.argv == nil { request.argv = rescue }
            try worker.launch(pty: startup.pty, request: request, output: startup.output)
        }
    }

    deinit {
        free(UnsafeMutableRawPointer(mutating: prepared.envp))
        free(UnsafeMutableRawPointer(mutating: prepared.argv))
    }
}
