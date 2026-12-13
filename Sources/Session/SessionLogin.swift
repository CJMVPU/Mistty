import Darwin

/// macOS login preserves the configured working directory with -l. For a
/// shell expression, bash's exec -l then starts the requested login shell.
nonisolated enum SessionLogin {
    struct Account {
        let username: [CChar]
        let hush: Bool

        static func current() -> Account? {
            SessionLogin.withCurrentRecord { record in
                guard let record, let name = record.pw_name else { return nil }
                var hush = false
                if let directory = record.pw_dir {
                    let home = Array(UnsafeBufferPointer(start: directory, count: strlen(directory)))
                    hush = (home + "/.hushlogin".utf8CString).withUnsafeBufferPointer { access($0.baseAddress!, F_OK) == 0 }
                }
                return Account(username: Array(UnsafeBufferPointer(start: name, count: strlen(name) + 1)), hush: hush)
            }
        }
    }

    /// The pointers in passwd are valid only while the caller consumes the record.
    static func withCurrentRecord<T>(_ body: (passwd?) -> T) -> T {
        var record = passwd()
        var found: UnsafeMutablePointer<passwd>?
        return withUnsafeTemporaryAllocation(of: CChar.self, capacity: 1024) { buffer in
            let status = getpwuid_r(getuid(), &record, buffer.baseAddress!, buffer.count, &found)
            return body(status == 0 && found != nil ? record : nil)
        }
    }

    static func withArguments<T>(
        _ command: UnsafePointer<UnsafePointer<CChar>?>, shell: Bool, account: Account?,
        _ body: (UnsafePointer<UnsafePointer<CChar>?>) -> T
    ) -> T {
        // These pointers are static ASCII literals. Configured argv and shell
        // bytes are passed through exactly, including non-UTF-8 path bytes.
        func literal(_ value: StaticString) -> UnsafePointer<CChar> {
            UnsafeRawPointer(value.utf8Start).assumingMemoryBound(to: CChar.self)
        }
        // An empty argv represents the allocation-failure rescue shell.
        guard command.pointee != nil else {
            return [literal("/bin/sh"), nil].withUnsafeBufferPointer { body($0.baseAddress!) }
        }
        guard let account else {
            if !shell { return body(command) }
            return [literal("/bin/sh"), literal("-c"), command.pointee, nil].withUnsafeBufferPointer { body($0.baseAddress!) }
        }
        return account.username.withUnsafeBufferPointer { name in
            var argv: [UnsafePointer<CChar>?] = [literal("/usr/bin/login")]
            if account.hush { argv.append(literal("-q")) }
            argv.append(contentsOf: [literal("-flp"), name.baseAddress])
            if shell, let expression = command.pointee {
                argv.append(contentsOf: [literal("/bin/bash"), literal("--noprofile"), literal("--norc"), literal("-c")])
                let script = Array("exec -l ".utf8CString.dropLast()) + UnsafeBufferPointer(start: expression, count: strlen(expression) + 1)
                return script.withUnsafeBufferPointer { bytes in
                    argv.append(contentsOf: [bytes.baseAddress, nil])
                    return argv.withUnsafeBufferPointer { body($0.baseAddress!) }
                }
            }
            var argument = command
            while let value = argument.pointee { argv.append(value); argument += 1 }
            argv.append(nil)
            return argv.withUnsafeBufferPointer { body($0.baseAddress!) }
        }
    }
}
