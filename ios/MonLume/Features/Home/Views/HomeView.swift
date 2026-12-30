import SwiftUI

struct HomeView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(AppRouter.self) private var router
    @State private var showSettings = false
    @State private var range: ChartRange = .sixM

    var body: some View {
        Group {
            if store.isEmpty {
                ContentUnavailableView {
                    Label("No finances yet", systemImage: "scope")
                } description: {
                    Text("Add a card in Cards, or explore with demo data.")
                } actions: {
                    Button("Load demo data") { store.startDemo() }.buttonStyle(.borderedProminent)
                }
                .background(Theme.canvas)
            } else { dashboard }
        }
        .navigationTitle("Home")
        .toolbar { OverflowMenu(showSettings: $showSettings) }
        .sheet(isPresented: $showSettings) { SettingsView() }
    }

    // MARK: Dashboard

    private var dashboard: some View {
        FPScroll {
            SyncStatusView()
            hero
            summaryTiles
            upcoming
            insights
        }
    }

    private var hero: some View {
        let nw = store.netWorth
        let history = Calculators.history(store.data)
        let change = Calculators.netWorthChange(Calculators.clip(history, months: range.months))
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Net worth").font(.subheadline.weight(.medium)).foregroundStyle(Theme.secondaryText)
                Spacer()
                if let change { changePill(change) }
            }
            MoneyText(money: nw.known)
                .font(.system(size: typeSize.isAccessibilitySize ? 34 : 42, weight: .bold, design: .rounded))
            Text("As of \(store.data.asOf.short). Cash and portfolio minus card exposure; other assets and loans aren't included.")
                .font(.caption).foregroundStyle(Theme.secondaryText)
            if history.count >= 2 {
                HistoryChart(points: history, primary: \.netWorth, primaryName: "Net worth", range: $range)
            } else {
                NoHistoryView()
            }
        }
        .fpCard(padding: 20)
        .background(
            RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                .fill(LinearGradient(colors: [Theme.accent.opacity(0.16), .clear], startPoint: .topLeading, endPoint: .center))
        )
    }

    private func changePill(_ c: Calculators.Change) -> some View {
        let up = !c.amount.isNegative
        let pct = c.percent.map { " (\(MoneyFormat.percent(abs($0), digits: 1)))" } ?? ""
        let text = store.prefs.hideBalances
            ? "\(up ? "Up" : "Down")\(pct) since \(c.since.short)"
            : "\(up ? "+" : "-")\(MoneyFormat.abbreviatedString(Money(paise: abs(c.amount.paise))))\(pct) since \(c.since.short)"
        return Pill(text: text, symbol: up ? "arrow.up.right" : "arrow.down.right", tint: up ? Theme.positive : Theme.negative)
            .accessibilityLabel("Net worth \(up ? "up" : "down")\(pct) since \(c.since.short)")
    }

    private var summaryTiles: some View {
        let nw = store.netWorth
        let tiles = Group {
            Button { router.tab = .wealth } label: {
                StatTile(title: "Cash", symbol: "banknote", money: nw.cash, caption: "Available now", tint: Theme.accent)
            }
            Button { router.tab = .cards } label: {
                StatTile(title: "Card exposure", symbol: "creditcard", money: nw.cardExposure,
                         caption: "\(store.data.cards.count) cards", tint: Theme.warning)
            }
        }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { tiles }
            VStack(spacing: 12) { tiles }
        }
        .buttonStyle(.plain)
    }

    private var upcoming: some View {
        let dues = store.data.cards
            .filter { $0.dueDate != nil && $0.remainingBilled.paise > 0 }
            .sorted { $0.dueDate! < $1.dueDate! }
            .prefix(3)
        return VStack(alignment: .leading, spacing: 12) {
            FPSectionHeader(title: "Upcoming")
            if dues.isEmpty {
                Text("No payments due.").font(.footnote).foregroundStyle(Theme.secondaryText).fpCard()
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(dues.enumerated()), id: \.element.id) { i, c in
                        NavigationLink { CardDetailView(cardID: c.id) } label: { dueRow(c) }.buttonStyle(.plain)
                        if i < dues.count - 1 { Divider().overlay(Theme.stroke) }
                    }
                }
                .fpCard(padding: 4)
            }
        }
    }

    private func dueRow(_ c: CardAccount) -> some View {
        let days = Calculators.daysUntil(c.dueDate!, from: store.data.asOf)
        let label = days < 0 ? "Overdue" : (days == 0 ? "Today" : "In \(days)d")
        let tint: Color = days < 0 ? Theme.negative : (days <= 7 ? Theme.warning : Theme.accent)
        return HStack(spacing: 12) {
            Pill(text: label, tint: tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(c.name).font(.subheadline.weight(.semibold))
                Text("Full amount due \(c.dueDate!.short)").font(.caption).foregroundStyle(Theme.secondaryText)
            }
            Spacer(minLength: 8)
            MoneyText(money: c.remainingBilled).font(.subheadline.weight(.semibold))
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.secondaryText).accessibilityHidden(true)
        }
        .padding(12)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var insights: some View {
        let d = store.data
        let coc = store.costOfCredit()
        let hasStatements = !d.statements.isEmpty
        let legacy = Calculators.audit(d.entries)
        let chargeCount = hasStatements ? coc.statementCount : d.entries.filter { $0.kind.isCharge }.count
        let high = d.cards.compactMap { c -> (CardAccount, Double)? in
            guard let u = Calculators.utilization(exposure: c.exposure, limit: c.limit), u >= 70 else { return nil }
            return (c, u)
        }.max { $0.1 < $1.1 }
        let f = store.funding
        return VStack(alignment: .leading, spacing: 12) {
            FPSectionHeader(title: "Insights")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12)], spacing: 12) {
                if chargeCount > 0 {
                    NavigationLink { AuditorView() } label: {
                        InsightCard(symbol: "magnifyingglass", tint: Theme.accent, title: "Cost of credit",
                                    message: hasStatements
                                        ? "\(store.display(coc.charges.net)) billed in net charges across \(coc.statementCount) statements." + (coc.needsReviewCount > 0 ? " \(coc.needsReviewCount) need review." : "")
                                        : "\(store.display(legacy.net)) billed in net charges. Open the audit to see each source.")
                    }
                }
                if let (c, u) = high {
                    NavigationLink { CardDetailView(cardID: c.id) } label: {
                        InsightCard(symbol: "exclamationmark.triangle.fill", tint: Theme.warning, title: "High utilisation",
                                    message: "\(c.name) is at \(MoneyFormat.percent(u, digits: 1)) of its limit.")
                    }
                }
                if store.exposure.paise > 0 {
                    NavigationLink { RoadmapView() } label: {
                        InsightCard(symbol: "flag.checkered", tint: Theme.lavender, title: "Debt-free outlook",
                                    message: f.isShortfall
                                        ? "Simplified projection is \(store.display(-f.difference)) short of card exposure. Not a payoff date."
                                        : "Simplified projection covers card exposure with \(store.display(f.difference)) to spare. Not a payoff date.")
                    }
                }
                Button { router.tab = .ai } label: {
                    InsightCard(symbol: "sparkles", tint: Theme.accent, title: "Ask MonLume",
                                message: "Get answers about charges, utilisation and returns, with sources.")
                }
            }
            .buttonStyle(.plain)
        }
    }
}
