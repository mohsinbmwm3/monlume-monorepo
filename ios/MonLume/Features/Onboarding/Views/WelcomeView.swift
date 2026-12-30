import SwiftUI

struct WelcomeView: View {
    @Environment(AppStore.self) private var store
    @Environment(SessionCoordinator.self) private var session

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(spacing: 12) {
                MonLumeWordmark()
                Text(Brand.tagline).font(.title3).foregroundStyle(Theme.secondaryText)
                Text("See exactly what your cards cost, compare repayment options, and plan debt-free dates. Everything stays on this device.")
                    .font(.body).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center).padding(.top, 8)
            }
            .padding(.horizontal, 32)
            .readableWidth()
            Spacer()
            VStack(spacing: 12) {
                Button { store.startDemo() } label: { Text("Start with demo").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                Button { store.startEmpty(); Task { await session.start() } } label: { Text("Add my finances").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered).controlSize(.large)
                    .disabled(!AppConfig.realDataEntryEnabled)
                if !AppConfig.realDataEntryEnabled {
                    Text("Entering your own data opens once the encrypted vault is approved. Try the demo for now.")
                        .font(.footnote).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
                }
                Text("Demo data is fictional. No sign-up or bank connection needed.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .padding(24)
            .frame(maxWidth: 480)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.canvas.ignoresSafeArea())
    }
}
