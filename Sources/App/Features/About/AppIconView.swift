import SwiftUI

/// The current Mistty application icon.
struct AppIconView: View {
    var body: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .scaledToFit()
            .frame(height: 128)
            .accessibilityLabel("Mistty Application Icon")
    }
}
