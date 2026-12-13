import Foundation

nonisolated extension UserDefaults {
    static var misttySuite: String? {
        #if DEBUG || MISTTY_TESTING || MISTTY_CLOCK_EXPERIMENT
        ProcessInfo.processInfo.environment["MISTTY_USER_DEFAULTS_SUITE"]
        #else
        nil
        #endif
    }

    static var mistty: UserDefaults {
        misttySuite.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }
}
