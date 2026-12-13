import Foundation
import os

// Shared namespace and logging for the native application and its core bridge.
enum TerminalRuntime {
    // Shared logger for terminal services.
    nonisolated static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier!,
        category: "mistty"
    )

}
