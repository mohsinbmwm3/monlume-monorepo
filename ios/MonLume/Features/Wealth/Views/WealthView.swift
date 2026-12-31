import SwiftUI
import Charts

struct WealthView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showSettings = false
    @State private var showAdd = false
    @State private var query = ""
    @State private var showCash = false
    @State private var angle: Double?
    @State private var range: ChartRange = .sixM

    var body: some View {
        Group {
            if store.data.holdings.isEmpty && store.data.totalCash == .zero && store.data.bankAccounts.isEmpty {
                ContentUnavailableView {
                    Label("No holdings", systemImage: "chart.pie")
                } description: { Text("Add a holding or your cash balance to see net worth.") }
                actions: { Button("Add holding") { showAdd = true }.buttonStyle(.borderedProminent) }
                .background(Theme.canvas)
            } else { dashboard }
        }
        .navigationTitle("Wealth")
        .searchable(text: $query, prompt: "Search holdings")
        .toolbar {
            OverflowMenu(showSettings: $showSettings)
            ToolbarItem(placement: .topBarTrailing) { Button { showAdd = true } label: { Label("Add holding", systemImage: "plus") } }
        }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .sheet(isPresented: $showAdd) { AddHoldingSheet() }
        .sheet(isPresented: $showCash) { CashSheet() }
    }

    private var dashboard: some View {
        FPScroll {
            SyncStatusView()
            hero
            performance
            allocation
            holdings
            netWorth
        }
    }

    // MARK: Hero

    private var hero: some View {
        let p = store.portfolio
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Current value").font(.subheadline.weight(.medium)).foregroundStyle(Theme.secondaryText)
                Spacer()
            }
            MoneyText(money: p.value)
                .font(.system(size: typeSize.isAccessibilitySize ? 34 : 42, weight: .bold, design: .rounded))
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { miniStats(p) }
                VStack(alignment: .leading, spacing: 10) { miniStats(p) }
            }
            Text("Valuations as entered, not live market prices. Annualised return (XIRR) needs dated cash flows and is unavailable.")
                .font(.caption2).foregroundStyle(Theme.secondaryText)
        }
        .fpCard(padding: 20)
        .background(
            RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                .fill(LinearGradient(colors: [Theme.accent.opacity(0.16), .clear], startPoint: .topLeading, endPoint: .center))
        )
    }

    @ViewBuilder private func miniStats(_ p: Calculators.PortfolioSummary) -> some View {
        miniStat("Invested", store.display(p.cost, .abbreviated), spoken: store.spoken(p.cost))
        miniStat("Gain", (p.gain.isNegative ? "" : "+") + store.display(p.gain, .abbreviated), spoken: store.spoken(p.gain),
                 tint: p.gain.isNegative ? Theme.negative : Theme.positive)
        miniStat("Absolute return", p.absoluteReturnPercent.map { MoneyFormat.percent($0) } ?? "n/a", spoken: p.absoluteReturnPercent.map { MoneyFormat.percent($0) } ?? "unavailable")
    }

    private func miniStat(_ title: String, _ value: String, spoken: String, tint: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(Theme.secondaryText)
            Text(value).font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(tint).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) \(spoken)")
    }

    // MARK: Performance

    private var performance: some View {
        let history = Calculators.history(store.data)
        return VStack(alignment: .leading, spacing: 12) {
            FPSectionHeader(title: "Performance", detail: store.isDemo ? "Fictional history" : nil)
            Group {
                if history.count >= 2 {
                    HistoryChart(points: history, primary: \.portfolio, primaryName: "Value",
                                 secondary: \.portfolioCost, secondaryName: "Invested", height: 170, range: $range)
                } else { NoHistoryView() }
            }
            .fpCard()
        }
    }

    // MARK: Allocation

    private var allocation: some View {
        let slices = Calculators.allocation(store.data.holdings)
        let sel = selectedSlice(slices)
        return VStack(alignment: .leading, spacing: 12) {
            FPSectionHeader(title: "Allocation")
            if slices.isEmpty {
                Text("Add holdings to see allocation.").font(.footnote).foregroundStyle(Theme.secondaryText).fpCard()
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 20) { donut(slices, sel); legend(slices, sel) }
                    VStack(alignment: .center, spacing: 16) { donut(slices, sel); legend(slices, sel) }
                }
                .fpCard()
            }
        }
    }

    private func color(_ slices: [Calculators.AllocationSlice], _ name: String) -> Color {
        let i = slices.firstIndex { $0.name == name } ?? 0
        return Theme.allocation(name, fallbackIndex: i)
    }

    private func donut(_ slices: [Calculators.AllocationSlice], _ sel: Calculators.AllocationSlice?) -> some View {
        ZStack {
            Chart(slices) { s in
                SectorMark(angle: .value("Value", s.value.rupees), innerRadius: .ratio(0.62), angularInset: 2)
                    .cornerRadius(4)
                    .foregroundStyle(by: .value("Class", s.name))
                    .opacity(sel == nil || sel?.name == s.name ? 1 : 0.4)
            }
            .chartForegroundStyleScale(domain: slices.map(\.name), range: slices.indices.map { Theme.allocation(slices[$0].name, fallbackIndex: $0) })
            .chartLegend(.hidden)
            .chartAngleSelection(value: $angle)
            VStack(spacing: 0) {
                Text(sel?.name ?? "Allocation").font(.caption).foregroundStyle(Theme.secondaryText)
                if let sel { Text(MoneyFormat.percent(sel.percent, digits: 1)).font(.system(.title3, design: .rounded).weight(.bold)) }
            }
        }
        .frame(width: 170, height: 170)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Allocation by asset class: " + slices.map { "\($0.name) \(MoneyFormat.percent($0.percent, digits: 1))" }.joined(separator: ", "))
    }

    private func legend(_ slices: [Calculators.AllocationSlice], _ sel: Calculators.AllocationSlice?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(slices) { s in
                HStack(spacing: 10) {
                    Circle().fill(color(slices, s.name)).frame(width: 10, height: 10).accessibilityHidden(true)
                    Text(s.name).font(.subheadline.weight(sel?.name == s.name ? .bold : .regular))
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(MoneyFormat.percent(s.percent, digits: 1)).font(.subheadline.weight(.semibold)).monospacedDigit()
                        Text(store.display(s.value, .abbreviated)).font(.caption).foregroundStyle(Theme.secondaryText).monospacedDigit()
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(s.name), \(MoneyFormat.percent(s.percent, digits: 1)), \(store.spoken(s.value))")
            }
        }
        .frame(minWidth: 180)
    }

    private func selectedSlice(_ slices: [Calculators.AllocationSlice]) -> Calculators.AllocationSlice? {
        guard let angle else { return nil }
        var run = 0.0
        for s in slices { run += s.value.rupees; if angle <= run { return s } }
        return nil
    }

    // MARK: Holdings

    private var holdings: some View {
        let list = store.data.holdings.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
        return VStack(alignment: .leading, spacing: 12) {
            FPSectionHeader(title: "Holdings", detail: "\(list.count)")
            if list.isEmpty {
                Text(query.isEmpty ? "No holdings yet." : "No holdings match “\(query)”.").font(.footnote).foregroundStyle(Theme.secondaryText).fpCard()
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { i, h in
                        NavigationLink { HoldingDetailView(holdingID: h.id) } label: { holdingRow(h) }.buttonStyle(.plain)
                        if i < list.count - 1 { Divider().overlay(Theme.stroke) }
                    }
                }
                .fpCard(padding: 4)
            }
        }
    }

    private func holdingRow(_ h: Holding) -> some View {
        let gain = h.value - h.cost
        let pct: Double? = h.cost.paise > 0 ? Double(gain.paise) / Double(h.cost.paise) * 100 : nil
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(h.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text("\(h.assetClass) · invested \(store.display(h.cost, .abbreviated))").font(.caption).foregroundStyle(Theme.secondaryText)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 4) {
                MoneyText(money: h.value, style: .abbreviated).font(.subheadline.weight(.semibold))
                if let pct {
                    Text("\(pct >= 0 ? "+" : "")\(MoneyFormat.percent(pct, digits: 1))").font(.caption.weight(.semibold))
                        .foregroundStyle(pct >= 0 ? Theme.positive : Theme.negative)
                }
            }
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.secondaryText).accessibilityHidden(true)
        }
        .padding(12)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    // MARK: Net worth

    private var netWorth: some View {
        let nw = store.netWorth
        return VStack(alignment: .leading, spacing: 12) {
            FPSectionHeader(title: "Net worth")
            VStack(spacing: 0) {
                Button { showCash = true } label: {
                    nwRow(store.data.bankAccounts.isEmpty ? "Cash" : "Cash entered by hand", store.data.cash, detail: "Tap to edit", symbol: "banknote", origin: store.cashOrigin)
                }.buttonStyle(.plain)
                ForEach(store.data.bankAccounts) { a in
                    Divider().overlay(Theme.stroke)
                    if let b = store.data.latestBalance(a.id) {
                        NavigationLink { BankAccountView(accountID: a.id) } label: { nwRow("\(a.institution) \(a.name)", b.amount, detail: "Balances and transactions", symbol: "building.columns", origin: store.origin(balance: b)) }.buttonStyle(.plain)
                    }
                }
                Divider().overlay(Theme.stroke)
                nwRow("Portfolio", nw.portfolio, symbol: "chart.pie")
                Divider().overlay(Theme.stroke)
                nwRow("Card exposure", -nw.cardExposure, symbol: "creditcard")
                Divider().overlay(Theme.stroke)
                nwRow("Known net worth", nw.known, symbol: "equal.circle", bold: true)
            }
            .fpCard(padding: 4)
            Label("Covers only what is entered here. Property, other loans and unlisted assets aren't included.", systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(Theme.secondaryText)
        }
    }

    private func nwRow(_ title: String, _ m: Money, detail: String? = nil, symbol: String, bold: Bool = false, origin: BalanceOrigin? = nil) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).frame(width: 24).foregroundStyle(Theme.accent).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(bold ? .bold : .regular))
                if let detail { Text(detail).font(.caption).foregroundStyle(Theme.secondaryText) }
                if let origin { OriginLabel(origin: origin) }
            }
            Spacer(minLength: 8)
            MoneyText(money: m).font(.subheadline.weight(.semibold))
        }
        .padding(12)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct HoldingDetailView: View {
    @Environment(AppStore.self) private var store
    let holdingID: String
    @State private var value: Double?
    @State private var date = Date()

    var body: some View {
        if let h = store.data.holdings.first(where: { $0.id == holdingID }) {
            Form {
                Section {
                    MetricRow(title: "Current value", money: h.value, detail: "As of \(h.valuationDate.short)")
                    MetricRow(title: "Invested cost", money: h.cost)
                    MetricRow(title: "Gain", money: h.value - h.cost)
                    if h.cost.paise > 0 {
                        LabeledContent("Absolute return", value: MoneyFormat.percent(Double((h.value - h.cost).paise) / Double(h.cost.paise) * 100))
                    }
                    HStack { Text("Status"); Spacer(); ProvenanceTag(provenance: h.provenance) }
                }
                Section("Update valuation") {
                    MoneyField(title: "New value", rupees: $value)
                    DatePicker("Valuation date", selection: $date, displayedComponents: .date)
                    Button("Save valuation") {
                        if let value, value >= 0 { store.updateHolding(id: h.id, value: .fromDouble(value), date: date) }
                    }.disabled(value == nil)
                }
                Section { Text("This shows facts about the holding. It is not a recommendation to buy or sell.").font(.footnote).foregroundStyle(.secondary) }
            }
            .scrollContentBackground(.hidden).background(Theme.canvas)
            .navigationTitle(h.name).navigationBarTitleDisplayMode(.inline)
            .onAppear { value = h.value.rupees }
        }
    }
}

struct AddHoldingSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var cls = "Equity"
    @State private var cost: Double?
    @State private var value: Double?

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $name)
                Picker("Asset class", selection: $cls) { ForEach(["Equity", "Debt", "Gold", "Property", "Other"], id: \.self) { Text($0) } }
                MoneyField(title: "Invested cost", rupees: $cost)
                MoneyField(title: "Current value", rupees: $value)
            }
            .navigationTitle("Add holding").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        store.addHolding(name: name, assetClass: cls, cost: .fromDouble(max(cost ?? 0, 0)), value: .fromDouble(max(value ?? 0, 0)))
                        dismiss()
                    }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || value == nil)
                }
            }
        }
    }
}

struct CashSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var cash: Double?
    var body: some View {
        NavigationStack {
            Form { MoneyField(title: "Cash balance", rupees: $cash) }
                .onAppear { cash = store.data.cash.rupees }
                .navigationTitle("Cash").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("Save") { store.updateCash(.fromDouble(max(cash ?? 0, 0))); dismiss() } }
                }
        }
        .presentationDetents([.medium])
    }
}
