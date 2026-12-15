import AppKit
import Observation
import SwiftUI

@MainActor @Observable final class ConfigurationErrorsState {
    var errors: [String] = []
}

/// Native macOS diagnostics sheet/window matching the Settings visual language.
struct ConfigurationErrorsView: View {
    let model: ConfigurationErrorsState
    let dismiss: () -> Void
    let edit: () -> Void
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(.orange)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Configuration Errors")
                        .font(.title3.weight(.semibold))
                    Text("Some settings could not be applied. Open Settings to review them, then restart.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(model.errors.enumerated()), id: \.offset) { index, message in
                        if index > 0 {
                            Divider()
                                .padding(.leading, 12)
                        }
                        HStack(alignment: .top, spacing: 10) {
                            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                .fill(Color.red.opacity(0.85))
                                .frame(width: 3)
                                .padding(.vertical, 2)
                            Text(verbatim: message)
                                .font(.system(size: 12.5, design: .monospaced))
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                    }
                }
            }
            .frame(minHeight: 160, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            HStack(spacing: 8) {
                Button {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(model.errors.joined(separator: "\n\n"), forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        copied = false
                    }
                } label: {
                    Label(copied ? "Copied" : "Copy Errors", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .disabled(model.errors.isEmpty)

                Spacer()

                Button("Close", action: dismiss)
                    .keyboardShortcut(.cancelAction)

                Button("Open Settings", action: edit)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 540, minHeight: 300)
    }
}
