import GhosttyKit

extension Ghostty {
    typealias SurfaceFault = SessionFailure
}

extension Ghostty.Surface {
    @MainActor func showFault(_ fault: SessionFailure) {
        callbackContext.status.pointee.faulted = true
        if let view = callbackContext.view {
            view.state.fault = fault
            view.state.childExitedMessage = nil
        } else {
            callbackContext.withGrid { grid in
                let written = TerminalWriteFrame.notice(on: grid) { $0.fault(fault) }
                if !written { Ghostty.logger.warning("Could not finish writing the session fault") }
                return true
            }
        }
    }
}
