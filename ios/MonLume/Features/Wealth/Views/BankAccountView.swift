import SwiftUI
import Charts

/// One bank account: its balances over time, whether statements add up, and its transactions.
struct BankAccountView: View {
    @Environment(AppStore.self) private var store
    let accountID: String
    @State private var search = ""

    var body: some View {
        if let a = store.data.bankAccounts.first(where: { $0.id == accountID }) {
            let months = BankHistory.months(accountID, store.data, matching: search)
            let checks = Array(BankHistory.checks(accountID, store.data).reversed())
            List {
                if search.isEmpty { balance; history; reconciliation(checks) }
                if months.isEmpty {
                    Section { Text(search.isEmpty ? "No transactions. Import a statement for this account to add them." : "Nothing matches.").foregroundStyle(Theme.secondaryText) }
                }
                ForEach(months) { m in
                    Section {
                        ForEach(m.transactions) { t in row(t) }
                    } header: { Text(m.start.formatted(.dateTime.month(.wide).year())) }
                    footer: { Text("In \(store.display(m.moneyIn)) · out \(store.display(m.moneyOut)). Includes transfers.") }
                }
            }
            .searchable(text: $search, prompt: "Search transactions")
            .navigationTitle("\(a.institution) \(a.name)").navigationBarTitleDisplayMode(.inline)
        } else { ContentUnavailableView("Account not found", systemImage: "building.columns") }
    }

    @ViewBuilder private var balance: some View {
        if let b = store.data.latestBalance(accountID) {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    MoneyText(money: b.amount).font(.title.weight(.bold))
                    OriginLabel(origin: store.origin(balance: b))
                }
                .accessibilityElement(children: .combine)
            } footer: { Text("The newest balance recorded here, not a live one. MonLume isn't connected to your bank.") }
        }
    }

    @ViewBuilder private var history: some View {
        let points = BankHistory.statementBalances(accountID, store.data)
        if points.count > 1 {
            Section("Statement balances") {
                Chart(points) { p in
                    LineMark(x: .value("Date", p.asOf), y: .value("Balance", p.amount.rupees)).foregroundStyle(Theme.accent).lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    PointMark(x: .value("Date", p.asOf), y: .value("Balance", p.amount.rupees)).foregroundStyle(Theme.accent)
                }
                .chartYAxis(store.prefs.hideBalances ? .hidden : .automatic)
                .frame(height: 150)
                .accessibilityLabel("Balances. " + points.map { "\($0.asOf.short) \(store.spoken($0.amount))" }.joined(separator: ", "))
                Text("Each dot is a printed balance. The line between them is only a guide.").font(.caption).foregroundStyle(Theme.secondaryText)
            }
        }
    }

    @ViewBuilder private func reconciliation(_ checks: [BankHistory.Check]) -> some View {
        if !checks.isEmpty {
            Section {
                ForEach(checks) { c in
                    VStack(alignment: .leading, spacing: 4) {
                        Label("\(c.from.asOf.short) to \(c.to.asOf.short)", systemImage: c.isReconciled ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(c.isReconciled ? Theme.positive : Theme.warning)
                        Text(c.isReconciled ? "In \(store.display(c.moneyIn)), out \(store.display(c.moneyOut)). Matches the change in balance."
                             : "\(store.display(c.unexplained)) of the change isn't covered by the transactions here. A statement in between may be missing.")
                            .font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                    .accessibilityElement(children: .combine)
                }
            } header: { Text("Do the statements add up?") }
        }
    }

    private func row(_ t: BankTransaction) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(t.title).font(.subheadline).lineLimit(2)
                Text([t.date.short, t.category, t.provenance == .verified ? nil : t.provenance.label].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(Theme.secondaryText)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text((t.direction == .credit ? "+" : "−") + store.display(t.amount)).font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(t.direction == .credit ? Theme.positive : Color.primary)
                if let b = t.balanceAfter { Text(store.display(b)).font(.caption).foregroundStyle(Theme.secondaryText).monospacedDigit() }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(t.title), \(t.date.short), \(store.spoken(t.amount)) \(t.direction == .credit ? "in" : "out")")
    }
}
