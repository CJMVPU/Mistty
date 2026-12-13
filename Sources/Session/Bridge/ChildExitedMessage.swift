import Foundation

extension TerminalRuntime {
    struct ChildExitedMessage {
        enum Level {
            case success, error
        }
        let text: String
        let level: Level

        init(_ exit: SessionWorker.Exit, abnormal: Bool) {
            level = abnormal || exit.code != 0 ? .error : .success
            if abnormal {
                let measure = Measurement.init(value: Double(exit.milliseconds), unit: UnitDuration.milliseconds)
                let formatter = MeasurementFormatter()
                if exit.milliseconds > 1000 {
                    formatter.unitOptions = .naturalScale
                } else {
                    formatter.unitOptions = .providedUnit
                }
                formatter.locale = .init(identifier: "en_US")
                text = "Process exited after **`\(formatter.string(from: measure))`**. Press any key to close the terminal."
            } else {
                text = SessionExitNotice.normal
            }
        }
    }
}

extension TerminalRuntime.Surface {
    @MainActor func childExited(_ exit: SessionWorker.Exit, command: SessionBytes?) {
        let context = callbackContext
        context.status.pointee.child_exited = true
        // The application delivers worker faults before presenting the exit.
        guard !context.status.pointee.faulted else { return }
        let plan = sessionExitPlan(exit.milliseconds, context.exitThreshold, context.waitAfterCommand)
        if let view = context.view, view.window != nil, exit.milliseconds > 0 {
            view.setChildExitedMessage(.init(exit, abnormal: plan.abnormal))
        } else {
            context.withGrid { grid in
                let written = TerminalWriteFrame.notice(on: grid) { notice in
                    let bytes = command.flatMap { command in
                        command.bytes.map { UnsafeBufferPointer(start: $0, count: command.count) }
                    }
                    return notice.exit(abnormal: plan.abnormal, runtime: exit.milliseconds, command: bytes)
                }
                if !written { TerminalRuntime.logger.warning("Could not finish writing the process exit notice") }
                return true
            }
        }
        if plan.close { requestClose() }
    }
}
