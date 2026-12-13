import SwiftUI
import UniformTypeIdentifiers
import UserNotifications
import AppKit

extension TerminalRuntime.App {
    static func closeSurface(_ userdata: UnsafeMutableRawPointer?) {
        surfaceContext(from: userdata)?.surface?.requestClose()
    }

    static func paste(_ userdata: UnsafeMutableRawPointer?, location: Clipboard) -> Bool {
        guard let context = surfaceContext(from: userdata) else { return false }
        return paste(context, location: location)
    }

    static func paste(_ context: TerminalRuntime.SurfaceCallbackContext, location: Clipboard) -> Bool {
        guard context.view != nil, let surface = context.surface,
              !context.status.pointee.read_only, let board = NSPasteboard.mistty(location) else { return false }
        if surface.wantsPasteEvent { return surface.pasteEvent(board.misttyAvailableMimes(), primary: location != Clipboard.standard) }
        guard let data = board.misttyData(forMime: "text/plain") else { return false }
        return surface.pasteClipboard(data)
    }

    private static func access(_ request: KittyClipboard, in context: TerminalRuntime.SurfaceCallbackContext) -> SelectionAccess {
        let policy = context.status.pointee.policy
        return SelectionAccess(rawValue: request.writing ? policy.clipboard_write : policy.clipboard_read) ?? .deny
    }

    static func handleClipboard(_ request: KittyClipboard, context: TerminalRuntime.SurfaceCallbackContext) {
        guard let view = context.view, context.surface != nil, context.clipboardGrants.valid(request.grant) else { return }
        let policy = access(request, in: context)
        guard policy != .deny else { context.sendClipboardReply(request.status(.denied)); return }
        guard !request.primary else { context.sendClipboardReply(request.status(.unsupported)); return }

        let items: [KittyClipboard.Item]
        let listing: [String]?
        switch request.operation {
        case .read(let types, let list):
            guard !context.status.pointee.read_only else { return }
            var cache: [String: Data] = [:]
            items = types.compactMap { type in
                let canonical = KittyClipboard.Item.canonical(type)
                guard let data = cache[canonical] ?? NSPasteboard.terminalClipboard.misttyData(forMime: canonical) else { return nil }
                cache[canonical] = data
                return .init(mime: type, data: data)
            }
            listing = list ? NSPasteboard.terminalClipboard.misttyAvailableMimes() : nil
        case .write(let contents):
            items = contents.isEmpty ? [.init(mime: "text/plain", data: Data())] : contents
            listing = nil
        }
        let contents = items.map { TerminalRuntime.ClipboardContent(mime: $0.mime, data: $0.data) }
        func finish(_ context: TerminalRuntime.SurfaceCallbackContext, accepted: Bool, remember: Bool) {
            guard let target = context.view, context.surface != nil, context.clipboardGrants.valid(request.grant) else { return }
            guard accepted, access(request, in: context) != .deny else { context.sendClipboardReply(request.status(.denied)); return }
            if remember && !request.password.isEmpty {
                context.clipboardGrants.remember(request.password, writing: request.writing, generation: request.grant.generation)
            }
            if request.writing {
                applyClipboard(contents, in: target, pasteboard: .terminalClipboard, confirm: false)
                context.sendClipboardReply(request.status(.done))
            } else {
                context.sendClipboardReply(KittyClipboard.readReply(id: request.id, bell: request.bell, primary: false,
                                                                   contents: items, listing: listing))
            }
        }
        guard policy == .ask && request.needsAccess && !request.grant.granted else {
            return finish(context, accepted: true, remember: false)
        }
        let preview = ClipboardConfirmationPreview(contents: contents, availableMimes: listing ?? [])
        view.pendingClipboardConfirmation = .init(
            surface: view, contents: preview.contents, kind: request.writing ? .kitty_write : .kitty_read,
            programName: request.name.isEmpty ? nil : request.name, canRemember: !request.password.isEmpty, preview: preview
        ) { [weak context] view, accepted, remember in
            guard let context, context.view === view else { return }
            finish(context, accepted: accepted, remember: remember)
        }
    }

    static func publishCopy(_ contents: [TerminalRuntime.ClipboardContent], to destination: SessionSelectionPolicy.Destination,
                            in view: TerminalRuntime.SurfaceView) {
        if destination == .clipboard || destination == .both {
            applyClipboard(contents, in: view, pasteboard: .terminalClipboard, confirm: false)
        }
        if destination == .primary || destination == .both, let board = NSPasteboard.mistty(Clipboard.selection) {
            applyClipboard(contents, in: view, pasteboard: board, confirm: false)
        }
    }

    private static func applyClipboard(
        _ contentArray: [TerminalRuntime.ClipboardContent], in surfaceView: TerminalRuntime.SurfaceView,
        pasteboard: NSPasteboard, confirm: Bool, permitting: @escaping () -> Bool = { true }
    ) {
        guard !contentArray.isEmpty else { return }

        // Assert there is only one text/plain entry. For security reasons we need
        // to guarantee this for now since our confirmation dialog only shows one.
        assert(contentArray.filter({ $0.mime == "text/plain" }).count <= 1,
               "clipboard contents should have at most one text/plain entry")

        if !confirm {
            // Apply writes allowed by policy immediately. Only writes that
            // require confirmation continue to the pending request below.
            let types = contentArray.compactMap { item in
                NSPasteboard.PasteboardType(mimeType: item.mime)
            }
            pasteboard.declareTypes(types, owner: nil)

            // Set data for each type
            for item in contentArray {
                guard let type = NSPasteboard.PasteboardType(mimeType: item.mime) else { continue }
                pasteboard.setData(item.data, forType: type)
            }
            return
        }

        // For confirmation, use the text/plain content if it exists
        guard let textPlainContent = contentArray.first(where: { $0.mime == "text/plain" }),
              let textPlainString = textPlainContent.string else {
            return
        }

        let request = TerminalRuntime.ClipboardConfirmationRequest(
            surface: surfaceView,
            contents: textPlainString,
            kind: .osc_52_write
        ) { _, confirmed, _ in
            guard confirmed, permitting() else { return }
            pasteboard.declareTypes([.string], owner: nil)
            pasteboard.setString(textPlainString, forType: .string)
        }
        surfaceView.pendingClipboardConfirmation = request
    }

}

extension TerminalRuntime.App {
    // OSC 52 reads use the standard pasteboard. The requested selector is
    // echoed back even when macOS has no corresponding selection.
    static func readSelection(_ destination: Clipboard, context: TerminalRuntime.SurfaceCallbackContext) {
        let status = context.status.pointee
        guard !status.read_only, let policy = SelectionAccess(rawValue: status.policy.clipboard_read),
              policy != .deny, let view = context.view, let data = NSPasteboard.terminalClipboard.misttyData(forMime: "text/plain") else { return }
        if policy == .allow {
            context.replySelection(data, destination: destination)
            return
        }
        let preview = ClipboardConfirmationPreview(contents: [.init(mime: "text/plain", data: data)], availableMimes: [])
        view.pendingClipboardConfirmation = .init(
            surface: view, contents: preview.contents, kind: .osc_52_read, preview: preview
        ) { [weak context] view, confirmed, _ in
            guard let context, context.view === view else { return }
            // Only the bytes that were previewed can be sent. A replacement,
            // cancellation or policy revocation must not reveal their contents.
            let access = SelectionAccess(rawValue: context.status.pointee.policy.clipboard_read) ?? .deny
            context.replySelection(confirmed && access != .deny ? data : Data(), destination: destination)
        }
    }

    static func writeSelection(_ encoded: [UInt8], to destination: Clipboard, context: TerminalRuntime.SurfaceCallbackContext) {
        guard let policy = SelectionAccess(rawValue: context.status.pointee.policy.clipboard_write), policy != .deny,
              let view = context.view, let pasteboard = NSPasteboard.mistty(destination),
              let data = SelectionTransfer.decode(encoded) else { return }
        applyClipboard([.init(mime: "text/plain", data: data)], in: view, pasteboard: pasteboard, confirm: policy == .ask) { [weak context, weak view] in
            guard let context, let view, context.view === view else { return false }
            return (SelectionAccess(rawValue: context.status.pointee.policy.clipboard_write) ?? .deny) != .deny
        }
    }
}
