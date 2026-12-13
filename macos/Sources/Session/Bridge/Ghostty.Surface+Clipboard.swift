import Foundation
import GhosttyKit

@MainActor extension Ghostty.Surface {
    var wantsPasteEvent: Bool {
        var enabled = false
        withInput { input in
            enabled = input.kittyPasteEvents
            return false
        }
        return enabled
    }

    func pasteEvent(_ names: [String], primary: Bool) -> Bool {
        let context = callbackContext
        guard !context.status.pointee.read_only, wantsPasteEvent, let password = context.clipboardGrants.pastePassword() else { return false }
        let reply = KittyClipboard.readReply(id: "", bell: false, primary: primary, contents: [],
                                              listing: Array(names.prefix(16)), password: password)
        if context.sendClipboardReply(reply) { return true }
        _ = context.clipboardGrants.check(password, writing: false)
        return false
    }

    /// The clipboard is read once. A confirmation rechecks the current mode
    /// before framing the original bytes, including after an alternate screen switch.
    func pasteClipboard(_ data: Data, confirmed: Bool = false) -> Bool {
        let context = callbackContext
        guard !data.isEmpty, let view = context.view, let worker = context.workers?.io, !context.status.pointee.read_only else { return false }
        let policy = context.status.pointee.policy
        let generation = context.clipboardGrants.check(Data(), writing: false, listingOnly: true)
        var bracketed = false, prompt = false, ready = false
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            withInput { input in
                guard !input.kittyPasteEvents else { return false }
                bracketed = input.bracketedPaste
                prompt = policy.protect_paste && !confirmed &&
                    !terminalPasteIsSafe(bytes.baseAddress!, bytes.count, bracketed && policy.trust_bracketed_paste)
                guard !prompt else { return false }
                input.scrollToBottom()
                ready = true
                return true
            }
            if ready {
                let frame = TerminalPasteFrame(bytes: bytes, bracketed: bracketed)
                ready = worker.enqueueWrite(count: frame.count, fill: frame.write)
            }
        }
        if prompt {
            guard let text = String(data: data, encoding: .utf8) else { return false }
            view.pendingClipboardConfirmation = .init(surface: view, contents: text, kind: .paste) { [weak self] view, accepted, _ in
                guard let self, accepted, callbackContext.view === view, callbackContext.clipboardGrants.valid(generation) else { return }
                _ = pasteClipboard(data, confirmed: true)
            }
        }
        return ready || prompt
    }
}
