import GhosttyKit

nonisolated extension TerminalModes {
    init(_ state: ghostty_terminal_modes_s) {
        self.init(tracking: .init(rawValue: state.mouse_tracking)!, wireFormat: .init(rawValue: state.mouse_format)!,
                  values: state.values, saved: state.saved, defaults: state.defaults)
    }

    var storage: ghostty_terminal_modes_s {
        .init(values: values, saved: saved, defaults: defaults,
              mouse_tracking: tracking.rawValue, mouse_format: wireFormat.rawValue)
    }
}

typealias ModeCommandResult = ghostty_mode_result_s
typealias ModeCapture = @convention(c) (UnsafeMutableRawPointer) -> Void

public nonisolated func terminalModeReply(
    _ number: UInt16, _ ansi: Bool, _ values: UInt64, _ clipboardRead: Bool, _ output: UnsafeMutablePointer<UInt8>
) -> Int {
    let status = TerminalMode.report(number: number, ansi: ansi, values: values, clipboardRead: clipboardRead)
    // ESC [ ? 65535 ; 4 $ y is the longest reply.
    var report = TerminalReportWriter(bytes: .init(start: output, count: 12))
    report.beginCSI()
    if !ansi { report.append(UInt8(ascii: "?")) }
    report.decimal(Int64(number))
    report.parameter(Int64(status.rawValue))
    report.append(UInt8(ascii: "$"))
    report.append(UInt8(ascii: "y"))
    return report.count
}

typealias TerminalModeStorage = ghostty_terminal_modes_s

nonisolated extension TerminalModeStorage {
    func enabled(_ mode: TerminalMode) -> Bool { values & mode.mask != 0 }

    mutating func set(_ mode: TerminalMode, enabled: Bool) {
        var modes = TerminalModes(self)
        _ = modes.update(.set, mask: mode.mask, enabled: enabled)
        self = modes.storage
    }
}
