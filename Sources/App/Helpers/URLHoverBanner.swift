import SwiftUI

struct URLHoverBanner: View {
    // True if we're hovering over the left URL view, so we can show it on the right.
    @State private var isHoveringURLLeft: Bool = false
    private let cornerRadius: CGFloat = 8
    let url: String

    private var displayedURL: String {
        UntrustedURL(url).displayString
    }

    var body: some View {
        ZStack {
            HStack {
                Spacer()
                VStack(alignment: .leading) {
                    Spacer()

                    pill(corners: .init(topLeading: cornerRadius))
                        .opacity(isHoveringURLLeft ? 1 : 0)
                        .allowsHitTesting(false)
                }
            }

            HStack {
                VStack(alignment: .leading) {
                    Spacer()

                    pill(corners: .init(topTrailing: cornerRadius))
                        .opacity(isHoveringURLLeft ? 0 : 1)
                        .onHover { hovering in
                            isHoveringURLLeft = hovering
                        }
                }
                Spacer()
            }
        }
    }

    private func pill(corners: RectangleCornerRadii) -> some View {
        let shape = UnevenRoundedRectangle(cornerRadii: corners, style: .continuous)
        return HStack(spacing: 5) {
            Image(systemName: "link")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
            Text(verbatim: displayedURL)
                .font(.system(size: 11.5))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            shape
                .fill(.regularMaterial)
                .overlay(
                    shape.strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5)
                )
                .shadow(color: .black.opacity(0.16), radius: 5, y: 1)
        )
    }
}
