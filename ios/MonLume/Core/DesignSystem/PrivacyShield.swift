import SwiftUI

/// Covers the app while it's inactive so the app-switcher snapshot shows no financial data. This hides the snapshot;
/// it doesn't prevent normal screenshots, which iOS doesn't allow apps to block.
struct PrivacyShield: View {
    var body: some View {
        ZStack {
            Theme.canvas.ignoresSafeArea()
            MonLumeWordmark()
        }
        .accessibilityHidden(true)
        .transition(.identity)
    }
}
