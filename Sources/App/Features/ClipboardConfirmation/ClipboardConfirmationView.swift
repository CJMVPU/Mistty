import SwiftUI

/// This delegate is notified of the completion result of the clipboard confirmation dialog.
protocol ClipboardConfirmationViewDelegate: AnyObject {
    func clipboardConfirmationComplete(_ action: ClipboardConfirmationView.Action, remember: Bool)
}

/// The SwiftUI view for showing a clipboard confirmation dialog.
struct ClipboardConfirmationView: View {
    enum Action: String {
        case cancel
        case confirm

        static func text(_ action: Action, _ reason: TerminalRuntime.ClipboardRequest) -> String {
            switch (action, reason) {
            case (.cancel, .paste):
                return "Cancel"
            case (.cancel, .osc_52_read), (.cancel, .osc_52_write),
                 (.cancel, .kitty_read), (.cancel, .kitty_write):
                return "Deny"
            case (.confirm, .paste):
                return "Paste"
            case (.confirm, .osc_52_read), (.confirm, .osc_52_write),
                 (.confirm, .kitty_read), (.confirm, .kitty_write):
                return "Allow"
            }
        }
    }

    /// The contents of the paste.
    let preview: ClipboardConfirmationPreview

    var contents: String { preview.contents }

    /// The type of the clipboard request
    let request: TerminalRuntime.ClipboardRequest

    /// The human friendly name of the requesting program, when the
    /// protocol carries one.
    var programName: String?

    /// True when the user's decision may be remembered as a session
    /// grant, showing the remember toggle.
    var canRemember: Bool = false

    /// Optional delegate to get results. If this is nil, then this view will never close on its own.
    weak var delegate: ClipboardConfirmationViewDelegate?

    /// Whether the user's decision should be remembered for the session.
    @State private var remember: Bool = false

    /// Used to track if we should rehide on disappear
    @State private var cursorHiddenCount: UInt = 0

    private var headingTitle: String {
        switch request {
        case .paste:
            return "Potentially Unsafe Paste"
        case .osc_52_read, .kitty_read:
            return "Allow Clipboard Read?"
        case .osc_52_write, .kitty_write:
            return "Allow Clipboard Write?"
        }
    }

    private var headingSymbol: String {
        switch request {
        case .paste: return "exclamationmark.triangle.fill"
        default: return "doc.on.clipboard.fill"
        }
    }

    private var headingColor: Color {
        switch request {
        case .paste: return .orange
        default: return .accentColor
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: headingSymbol)
                    .foregroundStyle(headingColor)
                    .font(.system(size: 30))
                    .frame(width: 36, alignment: .center)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 4) {
                    Text(headingTitle)
                        .font(.headline)
                    Text(request.text(name: programName))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(preview.items) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(item.summary)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                            if let text = item.text {
                                ScrollView {
                                    Text(verbatim: text)
                                        .font(.system(size: 12.5, design: .monospaced))
                                        .foregroundStyle(.primary)
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(10)
                                }
                                .frame(minHeight: 72, maxHeight: 140)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(Color(nsColor: .textBackgroundColor))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            if let image = item.image {
                                Image(nsImage: image)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(maxWidth: .infinity)
                                    .frame(maxHeight: 160)
                                    .padding(6)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(Color(nsColor: .textBackgroundColor))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                                    )
                            }
                        }
                    }
                    if !preview.availableMimes.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Available types")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(preview.availableMimes.joined(separator: "  ·  "))
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color(nsColor: .controlBackgroundColor))
                        )
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            HStack(spacing: 10) {
                if canRemember {
                    Toggle("Remember for this session", isOn: $remember)
                        .toggleStyle(.checkbox)
                        .font(.callout)
                }

                Spacer()

                Button(Action.text(.cancel, request)) { onCancel() }
                    .keyboardShortcut(.cancelAction)

                Button(Action.text(.confirm, request)) { onPaste() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .onAppear {
            // I can't find a better way to handle this. There is no API to detect
            // if the cursor is hidden and OTHER THINGS do unhide the cursor. So we
            // try to unhide it completely here and hope for the best. Issue #1516.
            cursorHiddenCount = Cursor.unhideCompletely()

            // If we didn't unhide anything, we just send an unhide to be safe.
            // I don't think the count can go negative on NSCursor so this handles
            // scenarios cursor is hidden outside of our own NSCursor usage.
            if cursorHiddenCount == 0 {
                _ = Cursor.unhide()
            }
        }
        .onDisappear {
            // Rehide if we unhid
            for _ in 0..<cursorHiddenCount {
                Cursor.hide()
            }
        }
    }

    private func onCancel() {
        delegate?.clipboardConfirmationComplete(.cancel, remember: false)
    }

    private func onPaste() {
        delegate?.clipboardConfirmationComplete(.confirm, remember: remember)
    }
}
