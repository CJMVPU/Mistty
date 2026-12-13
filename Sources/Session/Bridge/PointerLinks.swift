import Foundation

@MainActor final class SessionPointer {
    enum Event: Equatable { case motion, keyboard, button(UInt8, pressed: Bool) }
    var mods: UInt16 = 0
    var hidden = false
    var overLink = false
    let links = ScreenLinkIndex()
    private var pattern: PointerPattern?

    func link(_ target: PointerTarget, policy: SessionInputPolicy, matchText: Bool = false) -> ScreenLink? {
        guard let pin = target.pin else { return nil }
        if !matchText {
            guard target.source.pointer.pointee.mods == 8 else { return nil }
            if policy.osc8, let link = ScreenLink.explicit(at: pin, in: target.host.view) { return link }
        }
        guard policy.urls else { return nil }
        if pattern == nil { pattern = PointerPattern() }
        guard let pattern else { return nil }
        return links.lookup(pin, host: target.host, scan: pattern.scan)
    }
}

extension TerminalRuntime.SurfaceCallbackContext {
    func copyPointerLink() -> Bool {
        guard pointer.overLink, let channel = sessionGrid, let view else { return false }
        let text = channel.read { pointer.link(pointerTarget(channel.grid), policy: inputPolicy)?.text }
        guard let text else { return false }
        let link = TerminalRuntime.ClipboardContent(mime: "text/plain", data: Data(text.utf8))
        TerminalRuntime.App.publishCopy([link], to: .clipboard, in: view)
        return true
    }
}
