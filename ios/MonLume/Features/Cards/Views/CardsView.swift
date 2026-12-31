import SwiftUI

struct CardsView: View {
    @Environment(AppStore.self) private var store
    @State private var showSettings = false
    @State private var showAdd = false

    var body: some View {
        Group {
            if store.data.cards.isEmpty {
                ContentUnavailableView {
                    Label("No cards", systemImage: "creditcard")
                } description: {
                    Text("Add a card manually to see exposure and utilisation.")
                } actions: {
                    Button("Add card") { showAdd = true }.buttonStyle(.borderedProminent)
                    if store.canImport { ImportStatementButton() }
                }
                .background(Theme.canvas)
            } else { dashboard }
        }
        .navigationTitle("Cards")
        .toolbar {
            OverflowMenu(showSettings: $showSettings)
            ToolbarItem(placement: .topBarTrailing) { Button { showAdd = true } label: { Label("Add card", systemImage: "plus") } }
        }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .sheet(isPresented: $showAdd) { AddCardSheet() }
    }

    private var dashboard: some View {
        FPScroll {
            SyncStatusView()
            summary
            auditEntry
            tiles
            if !store.data.statements.isEmpty {
                NavigationLink { CardHistoryView() } label: {
                    HStack {
                        Label("Card debt trend", systemImage: "chart.bar").font(.subheadline.weight(.semibold))
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.secondaryText)
                    }
                    .fpCard()
                }
                .buttonStyle(.plain)
            }
            if store.canImport { ImportStatementButton().font(.subheadline.weight(.semibold)).fpCard() }
            NavigationLink { LedgerView() } label: {
                HStack {
                    Label("Transaction ledger", systemImage: "list.bullet.rectangle").font(.subheadline.weight(.semibold))
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.secondaryText)
                }
                .fpCard()
            }
            .buttonStyle(.plain)
        }
    }

    private var summary: some View {
        let cards = store.data.cards
        let limit = Calculators.totalKnownLimit(cards)
        let util = Calculators.utilization(exposure: store.exposure, limit: limit)
        let available = limit.map { $0 - store.exposure }
        return HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Total exposure").font(.subheadline.weight(.medium)).foregroundStyle(Theme.secondaryText)
                MoneyText(money: store.exposure).font(.system(size: 34, weight: .bold, design: .rounded))
                if let limit, let available {
                    Text("\(store.display(available, .abbreviated)) available of \(store.display(limit, .abbreviated))")
                        .font(.caption).foregroundStyle(Theme.secondaryText)
                } else {
                    Text("Add every card limit to see overall utilisation.").font(.caption).foregroundStyle(Theme.secondaryText)
                }
                Text("Limits treated as independent.").font(.caption2).foregroundStyle(Theme.secondaryText)
            }
            Spacer(minLength: 0)
            UtilizationRing(percent: util)
        }
        .fpCard(padding: 20)
    }

    private var auditEntry: some View {
        let c = store.costOfCredit()
        let legacy = Calculators.audit(store.data.entries)
        let hasStatements = !store.data.statements.isEmpty
        let net = hasStatements ? c.charges.net : legacy.net
        let detail: String = hasStatements
            ? (c.needsReviewCount > 0 ? "\(c.needsReviewCount) of \(c.statementCount) statement\(c.statementCount == 1 ? "" : "s") to review" : (c.statementCount == 1 ? "The statement reconciles" : "All \(c.statementCount) statements reconcile"))
            : "No statements yet"
        return NavigationLink { AuditorView() } label: {
            HStack(spacing: 14) {
                Image(systemName: "magnifyingglass.circle.fill").font(.system(size: 34))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Cost of credit").font(.headline)
                    Text(hasStatements ? "\(store.display(net)) net billed charges" : detail).font(.footnote).opacity(0.9)
                    if hasStatements { Text(detail).font(.caption).opacity(0.85) }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.bold))
            }
            .foregroundStyle(.white)          // on a dark gradient in both appearances
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(LinearGradient(colors: [Color(hex: 0x3A2FC4), Color(hex: 0x6C5CE7)], startPoint: .leading, endPoint: .trailing),
                        in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Cost of credit. \(hasStatements ? "\(store.spoken(net)) net billed charges. \(detail)" : detail)")
    }

    private var tiles: some View {
        VStack(alignment: .leading, spacing: 12) {
            FPSectionHeader(title: "Your cards", detail: "\(store.data.cards.count)")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12)], spacing: 12) {
                ForEach(Array(store.data.cards.enumerated()), id: \.element.id) { i, c in
                    NavigationLink { CardDetailView(cardID: c.id) } label: { CardTile(card: c, index: i) }
                        .buttonStyle(.plain)
                }
            }
        }
    }
}

struct AddCardSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var limit: Double?
    @State private var billed: Double?

    var body: some View {
        NavigationStack {
            Form {
                TextField("Card name", text: $name)
                MoneyField(title: "Credit limit (optional)", rupees: $limit)
                MoneyField(title: "Remaining billed", rupees: $billed)
                Text("An unknown limit stays unknown; utilisation is not calculated without it.").font(.footnote).foregroundStyle(.secondary)
            }
            .navigationTitle("Add card").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        store.addCard(name: name, limit: limit.flatMap { $0 > 0 ? Money.fromDouble($0) : nil }, billed: .fromDouble(max(billed ?? 0, 0)))
                        dismiss()
                    }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

struct CardDetailView: View {
    @Environment(AppStore.self) private var store
    let cardID: String
    @State private var showPayment = false
    @State private var showEdit = false

    var body: some View {
        if let c = store.card(cardID) {
            let entries = store.data.entries.filter { $0.cardID == c.id }.sorted { $0.date > $1.date }
            let index = store.data.cards.firstIndex { $0.id == c.id } ?? 0
            let plans = store.data.emiPlans.filter { $0.cardID == c.id }
            FPScroll {
                CardTile(card: c, index: index)

                CardBalancesSection(card: c)

                VStack(alignment: .leading, spacing: 12) {
                    FPSectionHeader(title: "Exposure breakdown")
                    VStack(spacing: 0) {
                        detailRow("Remaining billed", c.remainingBilled, note: c.dueDate.map { "Due \($0.short)" })
                        Divider().overlay(Theme.stroke)
                        detailRow("Posted, unbilled", c.postedUnbilled)
                        Divider().overlay(Theme.stroke)
                        detailRow("Future EMI principal", c.futureEMIPrincipal, note: "Not yet billed")
                        Divider().overlay(Theme.stroke)
                        if let a = c.available { detailRow("Available limit", a) }
                        else { textRow("Available limit", "Unknown") }
                        Divider().overlay(Theme.stroke)
                        detailRow("Pending (not counted)", c.pending, note: "Not posted yet")
                    }
                    .fpCard(padding: 4)
                    HStack(alignment: .firstTextBaseline) { ProvenanceTag(provenance: c.provenance); OriginLabel(origin: store.origin(card: c)); Spacer() }
                }

                VStack(alignment: .leading, spacing: 12) {
                    FPSectionHeader(title: "Actions")
                    VStack(spacing: 0) {
                        actionRow("Record a payment", "arrow.left.arrow.right") { showPayment = true }
                        Divider().overlay(Theme.stroke)
                        actionRow("Edit limit and balances", "pencil") { showEdit = true }
                        Divider().overlay(Theme.stroke)
                        NavigationLink { CardHistoryView(cardID: c.id) } label: { rowLabel("Statement history", "chart.bar") }.buttonStyle(.plain)
                        Divider().overlay(Theme.stroke)
                        NavigationLink { AuditorView(cardID: c.id) } label: { rowLabel("Audit charges", "magnifyingglass") }.buttonStyle(.plain)
                        ForEach(plans) { p in
                            Divider().overlay(Theme.stroke)
                            NavigationLink { EMIDetailView(planID: p.id) } label: { rowLabel(p.name, "arrow.triangle.2.circlepath") }.buttonStyle(.plain)
                        }
                    }
                    .fpCard(padding: 4)
                }

                VStack(alignment: .leading, spacing: 12) {
                    FPSectionHeader(title: "Recent activity")
                    if entries.isEmpty {
                        Text("No activity yet.").font(.footnote).foregroundStyle(Theme.secondaryText).fpCard()
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(entries.prefix(8).enumerated()), id: \.element.id) { i, e in
                                LedgerRow(entry: e).padding(12)
                                if i < min(entries.count, 8) - 1 { Divider().overlay(Theme.stroke) }
                            }
                        }
                        .fpCard(padding: 4)
                    }
                }
            }
            .navigationTitle(c.name).navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showPayment) { PaymentSheet(card: c) }
            .sheet(isPresented: $showEdit) { EditCardSheet(card: c) }
        } else {
            ContentUnavailableView("Card not found", systemImage: "creditcard")
        }
    }

    private func detailRow(_ title: String, _ m: Money, note: String? = nil) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline)
                if let note { Text(note).font(.caption).foregroundStyle(Theme.secondaryText) }
            }
            Spacer(minLength: 8)
            MoneyText(money: m).font(.subheadline.weight(.semibold))
        }
        .padding(12).accessibilityElement(children: .combine)
    }
    private func textRow(_ title: String, _ value: String) -> some View {
        HStack { Text(title).font(.subheadline); Spacer(); Text(value).font(.subheadline.weight(.semibold)) }.padding(12)
    }
    private func rowLabel(_ title: String, _ symbol: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).frame(width: 24).foregroundStyle(Theme.accent).accessibilityHidden(true)
            Text(title).font(.subheadline.weight(.medium)).multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.secondaryText).accessibilityHidden(true)
        }
        .padding(12).contentShape(Rectangle())
    }
    private func actionRow(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { rowLabel(title, symbol) }.buttonStyle(.plain)
    }
}

struct PaymentSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let card: CardAccount
    @State private var amount: Double?
    @State private var error: String?
    @State private var account: String?

    var body: some View {
        NavigationStack {
            Form {
                MoneyField(title: "Amount", rupees: $amount)
                if !store.data.bankAccounts.isEmpty {
                    Picker("Paid from", selection: $account) {
                        Text("Cash entered by hand").tag(String?.none)
                        ForEach(store.data.bankAccounts) { Text("\($0.institution) \($0.name)").tag(String?.some($0.id)) }
                    }
                }
                Text("Records a transfer from \(account == nil ? "cash" : "this account") to \(card.name). It reduces both balances once, and does not count as spending.")
                    .font(.footnote).foregroundStyle(.secondary)
                if let error { Text(error).foregroundStyle(Theme.negative).font(.footnote) }
            }
            .navigationTitle("Record payment").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let m = Money.fromDouble(amount ?? 0)
                        if store.recordPayment(m, cardID: card.id, from: account) { dismiss() }
                        else { error = "Enter an amount up to the balance you're paying from and the card's billed plus unbilled balance." }
                    }.disabled((amount ?? 0) <= 0)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

struct EditCardSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let card: CardAccount
    @State private var limit: Double?
    @State private var billed: Double?
    @State private var unbilled: Double?

    var body: some View {
        NavigationStack {
            Form {
                MoneyField(title: "Credit limit", rupees: $limit)
                MoneyField(title: "Remaining billed", rupees: $billed)
                MoneyField(title: "Posted, unbilled", rupees: $unbilled)
                Text("Edits are saved as entered by you and update every screen.").font(.footnote).foregroundStyle(.secondary)
            }
            .onAppear { limit = card.limit?.rupees; billed = card.remainingBilled.rupees; unbilled = card.postedUnbilled.rupees }
            .navigationTitle("Edit \(card.name)").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        var c = card
                        c.limit = (limit ?? 0) > 0 ? .fromDouble(limit!) : nil
                        c.remainingBilled = .fromDouble(max(billed ?? 0, 0))
                        c.postedUnbilled = .fromDouble(max(unbilled ?? 0, 0))
                        store.updateCard(c); dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }
}
