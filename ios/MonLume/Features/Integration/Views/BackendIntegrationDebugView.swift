#if DEBUG
import SwiftUI

/// DEBUG ONLY developer screen: fetches read-only insights from the local mock backend using synthetic identities and
/// shows them as-is. It never reads or writes the app's own records.
struct BackendIntegrationDebugView: View {
    @State private var env: DebugIntegrationEnvironment?
    @State private var setupError: String?
    @State private var choice: LocalIdentityAuthentication.Identity?

    var body: some View {
        Form {
            if let env {
                content(env)
            } else if let setupError {
                Text(setupError).foregroundStyle(Theme.negative)
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Local backend")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard env == nil else { return }
            do { let e = try await DebugIntegrationEnvironment(); env = e; choice = e.identity.identity }
            catch { setupError = "The local backend configuration isn't valid." }
        }
    }

    @ViewBuilder private func content(_ env: DebugIntegrationEnvironment) -> some View {
        let vm = env.viewModel
        Section {
            Text("Debug build only. Fetches fictional data from \(env.configuration.baseURL.absoluteString). Your own records aren't read or changed.")
                .font(.footnote).foregroundStyle(Theme.secondaryText)
            Picker("Identity", selection: $choice) {
                Text("None").tag(LocalIdentityAuthentication.Identity?.none)
                ForEach(LocalIdentityAuthentication.Identity.allCases) { Text($0.rawValue.capitalized).tag(Optional($0)) }
            }
            .onChange(of: choice) { _, new in env.switchIdentity(new) }
            HStack {
                Button("Fetch") { vm.refresh() }.disabled(vm.isLoading)
                Spacer()
                if vm.isLoading { Button("Cancel", role: .destructive) { vm.cancel() } }
            }
            LabeledContent("Period", value: "\(vm.from.string) to \(vm.to.string)")
        }
        Section("Health") { state(vm.health) { Text($0 ? "Reachable" : "Not ok") } }
        Section("Account") {
            state(vm.account) { a in
                LabeledContent("User", value: a.userID)
                LabeledContent("Sync", value: String(describing: a.syncState))
                LabeledContent("Overview supported", value: a.supports(.overview) ? "Yes" : "No")
                LabeledContent("Plan preview supported", value: a.supports(.planPreview) ? "Yes" : "No")
            }
        }
        Section("Overview") {
            state(vm.overview) { o in
                LabeledContent("Net worth", value: MoneyFormat.fullString(o.netWorth.netWorth))
                LabeledContent("Complete", value: o.isComplete ? "Yes" : "No, partial data")
                LabeledContent("True total", value: o.netWorth.isTrueTotal ? "Yes" : "No, known items only")
                LabeledContent("Cash", value: MoneyFormat.fullString(o.cash.total))
                LabeledContent("Known card exposure", value: MoneyFormat.fullString(o.cards.knownExposure))
                ForEach(o.cards.items) { c in
                    LabeledContent(c.cardID, value: c.exposure.map(MoneyFormat.fullString) ?? "Unknown")
                }
                ForEach(o.warnings) { Label($0.code, systemImage: "exclamationmark.triangle").font(.footnote) }
            }
        }
        Section("Charges audit") {
            state(vm.chargesAudit) { a in
                LabeledContent("Net charges", value: MoneyFormat.fullString(a.netCharges))
                LabeledContent("Billed, not confirmed paid", value: MoneyFormat.fullString(a.billedNotConfirmedPaid))
                ForEach(a.warnings) { Label($0.code, systemImage: "exclamationmark.triangle").font(.footnote) }
            }
        }
        Section("Cost of credit") {
            state(vm.costOfCredit) { c in
                LabeledContent("Net charges", value: MoneyFormat.fullString(c.charges.net))
                LabeledContent("Outstanding", value: MoneyFormat.fullString(c.outstanding))
                LabeledContent("Future EMI principal", value: MoneyFormat.fullString(c.futureEMIPrincipal) + (c.futureEMIPrincipalIsComplete ? "" : " (partial)"))
                if !c.excludedCurrencies.isEmpty { Text("Excluded currencies: \(c.excludedCurrencies.joined(separator: ", "))").font(.footnote) }
            }
        }
    }

    @ViewBuilder private func state<V: Equatable, Content: View>(_ s: LoadState<V>, @ViewBuilder _ content: @escaping (V) -> Content) -> some View {
        switch s {
        case .idle: Text("Not fetched").foregroundStyle(Theme.secondaryText)
        case .loading: ProgressView()
        case .failed(let f): Label(f.message, systemImage: "exclamationmark.circle").foregroundStyle(Theme.secondaryText)
        case .loaded(let v): content(v)
        }
    }
}
#endif
