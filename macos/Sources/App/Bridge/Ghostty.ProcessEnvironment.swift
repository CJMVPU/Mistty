import Darwin
import Foundation

nonisolated enum ApplicationProcess {
    // Captured before the application raises its own limit. PTY children
    // inherit the caller's limit even when the app opens many windows.
    static let inheritedLimits: rlimit? = {
        signal(SIGPIPE, SIG_IGN)
        configureLocale()
        var old = rlimit()
        guard getrlimit(RLIMIT_NOFILE, &old) == 0 else { return nil }
        if old.rlim_cur < old.rlim_max {
            // Darwin defines RLIM_INFINITY as the largest signed 64-bit value.
            let unlimited = rlim_t(Int64.max)
            var low = old.rlim_cur
            var high = old.rlim_max == unlimited ? max(low, 1 << 20) : old.rlim_max
            if old.rlim_max != unlimited { low = high }
            repeat {
                let current = low + (high - low) / 2
                var desired = rlimit(rlim_cur: current, rlim_max: old.rlim_max)
                if setrlimit(RLIMIT_NOFILE, &desired) == 0 { low = current } else { high = current }
            } while high - low > 1
        }
        return old
    }()

    private static func configureLocale() {
        if getenv("LANG")?.pointee ?? 0 == 0,
           let language = Locale.current.language.languageCode?.identifier,
           let region = Locale.current.region?.identifier {
            setenv("LANG", "\(language)_\(region).UTF-8", 1)
        }
        if setlocale(LC_ALL, "") != nil { return }
        if getenv("LANG")?.pointee ?? 0 != 0 {
            unsetenv("LANG")
            if let value = setlocale(LC_ALL, ""), strcmp(value, "C") != 0 { return }
        }
        if setlocale(LC_ALL, "en_US.UTF-8") != nil { setenv("LANG", "en_US.UTF-8", 1) }
    }
}
