import SwiftUI
import Charts

/// Six months from statements, for one card or for all of them. Months without a statement are named and left out of the bars, never filled in.
struct CardHistoryView: View {
    @Environment(AppStore.self) private var store
    var cardID: String? = nil
    @State private var measure: Measure = .owed
    @State private var selected: String?

    enum Measure: String, CaseIterable, Identifiable {
        case owed = "Balance", charges = "Charges", spending = "Spending", payments = "Payments"
        var id: String { rawValue }
        func value(_ p: CardHistory.Point) -> Money { switch self { case .owed: p.owed; case .charges: p.netCharges; case .spending: p.spending; case .payments: p.payments } }
        var note: String {
            switch self {
            case .owed: "Closing balance printed on each month's statement."
            case .charges: "Interest, fees and taxes billed, less reversals."
            case .spending: "Purchases less refunds."
            case .payments: "Payments received by the bank."
            }
        }
    }

    var body: some View {
        let points = CardHistory.trend(statements: store.data.statements, cardID: cardID)
        Group {
            if points.isEmpty {
                ContentUnavailableView {
                    Label("No statements yet", systemImage: "chart.bar")
                } description: { Text("History is built from card statements. Import one for each month you want to see.") }
                actions: { if store.canImport { ImportStatementButton().buttonStyle(.borderedProminent) } }
                .background(Theme.canvas)
            } else {
                FPScroll {
                    trend(points)
                    if let cardID, let c = store.card(cardID) { months(c); instalments(c) }
                }
            }
        }
        .navigationTitle(cardID.flatMap { store.card($0)?.name } ?? "Card debt trend").navigationBarTitleDisplayMode(.inline)
    }

    // MARK: Chart

    private func label(_ p: CardHistory.Point) -> String { p.month.formatted(.dateTime.month(.abbreviated).year(.twoDigits)) }

    private func trend(_ points: [CardHistory.Point]) -> some View {
        let sel = points.first { label($0) == selected } ?? points.last!
        return VStack(alignment: .leading, spacing: 12) {
            Picker("Show", selection: $measure) { ForEach(Measure.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
            VStack(alignment: .leading, spacing: 2) {
                Text(label(sel)).font(.caption).foregroundStyle(Theme.secondaryText)
                MoneyText(money: measure.value(sel)).font(.title2.weight(.bold))
                if sel.isPartial { Label("No statement for \(names(sel))", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(Theme.warning) }
            }
            .accessibilityElement(children: .combine)
            chart(points)
            Text(measure.note + " " + (points.contains(where: \.isPartial) ? "Lighter bars leave out a card with no statement that month." : "")).font(.caption).foregroundStyle(Theme.secondaryText)
            if measure == .owed, let c = CardHistory.change(points) {
                Text("\(store.display(Money(paise: abs(c.difference.paise)))) \(c.difference.paise > 0 ? "more" : c.difference.paise < 0 ? "less" : "difference") owed than in \(label(c.from)), comparing \(label(c.from)) with \(label(c.to)).")
                    .font(.footnote.weight(.semibold))
            }
        }
        .fpCard(padding: 20)
    }

    @ViewBuilder private func chart(_ points: [CardHistory.Point]) -> some View {
        let base = Chart(points) { p in
            BarMark(x: .value("Month", label(p)), y: .value(measure.rawValue, measure.value(p).rupees))
                .foregroundStyle(p.isPartial ? Theme.accent.opacity(0.35) : Theme.accent).cornerRadius(4)
        }
        .chartXScale(domain: points.map(label))
        .chartXSelection(value: $selected)
        .frame(height: 190)
        .accessibilityLabel("\(measure.rawValue) by month. " + points.map { "\(label($0)) \(store.spoken(measure.value($0)))\($0.isPartial ? ", incomplete" : "")" }.joined(separator: ", "))
        if store.prefs.hideBalances { base.chartYAxis(.hidden) } else {
            base.chartYAxis {
                AxisMarks(position: .leading) { v in
                    AxisGridLine().foregroundStyle(Theme.stroke)
                    AxisValueLabel { if let d = v.as(Double.self) { Text(MoneyFormat.abbreviatedString(.fromDouble(d))).foregroundStyle(Theme.secondaryText) } }
                }
            }
        }
    }
    private func names(_ p: CardHistory.Point) -> String { p.missingCards.map { store.card($0)?.name ?? "a removed card" }.joined(separator: ", ") }

    // MARK: Months of one card

    private func months(_ c: CardAccount) -> some View {
        let rows = Array(CardHistory.months(card: c.id, statements: store.data.statements).reversed())
        let stale = rows.first?.statement.map { CardHistory.isNewerExpected(after: $0, now: Date()) } ?? false
        return VStack(alignment: .leading, spacing: 12) {
            FPSectionHeader(title: "Month by month")
            if stale { Label("A newer statement should be out by now.", systemImage: "calendar.badge.exclamationmark").font(.footnote).foregroundStyle(Theme.warning) }
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { i, m in
                    if let s = m.statement { NavigationLink { StatementDetailView(statementID: s.id) } label: { row(m, s) }.buttonStyle(.plain) }
                    else {
                        Label("\(m.date.formatted(.dateTime.month(.wide).year())): statement missing", systemImage: "calendar.badge.exclamationmark")
                            .font(.subheadline).foregroundStyle(Theme.warning).padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if i < rows.count - 1 { Divider().overlay(Theme.stroke) }
                }
            }
            .fpCard(padding: 4)
        }
    }

    private func row(_ m: CardHistory.Month, _ s: Statement) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if let r = m.result { StatusBadge(status: r.status, compact: true) }
                Text(s.periodEnd.formatted(.dateTime.month(.wide).year())).font(.subheadline.weight(.semibold))
                Spacer(minLength: 8)
                MoneyText(money: s.printedClosingBalance).font(.subheadline.weight(.semibold))
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.secondaryText).accessibilityHidden(true)
            }
            if let t = m.totals {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading, spacing: 6) {
                    fact("Opening", t.opening); fact("Purchases", t.purchases); fact("Payments", t.payments)
                    if t.refunds.paise + t.reversals.paise > 0 { fact("Refunds, reversals", t.refunds + t.reversals) }
                    if t.interest.paise > 0 { fact("Interest", t.interest) }
                    if t.fees.paise > 0 { fact("Fees", t.fees) }
                    if t.taxes.paise > 0 { fact("GST", t.taxes) }
                    if t.emiInstalments.paise > 0 { fact("EMI instalments", t.emiInstalments) }
                    fact("Minimum due", s.minimumDue); fact("Limit", s.creditLimit); fact("Available", s.availableLimit)
                    if let u = m.utilisation { fact("Limit used", text: MoneyFormat.percent(u * 100, digits: 0)) }
                }
            }
            if let r = m.result, r.status.needsReview { Text(r.status.label).font(.caption).foregroundStyle(Theme.warning) }
        }
        .padding(12).contentShape(Rectangle()).accessibilityElement(children: .combine)
    }
    private func fact(_ title: String, _ m: Money?) -> some View { fact(title, text: m.map { store.display($0) } ?? "Not printed") }
    private func fact(_ title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 1) { Text(title).font(.caption2).foregroundStyle(Theme.secondaryText); Text(text).font(.caption.weight(.medium)).monospacedDigit() }
    }

    @ViewBuilder private func instalments(_ c: CardAccount) -> some View {
        let list = CardHistory.instalments(card: c.id, statements: store.data.statements)
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                FPSectionHeader(title: "EMIs on statements")
                VStack(spacing: 0) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { i, e in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(e.title).font(.subheadline.weight(.semibold))
                                Text("Instalment \(e.billed) of \(e.total) · \(e.lastBilled.short)").font(.caption).foregroundStyle(Theme.secondaryText)
                            }
                            Spacer(minLength: 8)
                            MoneyText(money: e.amount).font(.subheadline.weight(.semibold))
                        }
                        .padding(12).accessibilityElement(children: .combine)
                        if i < list.count - 1 { Divider().overlay(Theme.stroke) }
                    }
                }
                .fpCard(padding: 4)
                Text("The principal still to be billed isn't printed on these lines, so it isn't estimated. Enter it under Edit if you know it.").font(.caption).foregroundStyle(Theme.secondaryText)
            }
        }
    }
}

/// Statement balance, today's estimate and a provider's figure, side by side so none is mistaken for another.
struct CardBalancesSection: View {
    @Environment(AppStore.self) private var store
    let card: CardAccount
    var body: some View {
        let origin = store.origin(card: card), b = CardHistory.balances(card, statements: store.data.statements, origin: origin)
        VStack(alignment: .leading, spacing: 12) {
            FPSectionHeader(title: "Balance")
            VStack(spacing: 0) {
                row("On the last statement", b.statement?.amount, note: b.statement.map { "True on \($0.asOf.short), not today" } ?? "No statement imported")
                Divider().overlay(Theme.stroke)
                row("Outstanding now, estimated", b.estimated, note: "Billed and unbilled amounts recorded here. \(origin.kind.label).")
                Divider().overlay(Theme.stroke)
                row("Confirmed by your bank", b.provider?.amount, note: b.provider.map { p in p.asOf.map { "As of \($0.short)" } ?? "Date not given" } ?? "Not available. MonLume isn't connected to any bank.")
            }
            .fpCard(padding: 4)
        }
    }
    private func row(_ title: String, _ m: Money?, note: String) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) { Text(title).font(.subheadline); Text(note).font(.caption).foregroundStyle(Theme.secondaryText) }
            Spacer(minLength: 8)
            if let m { MoneyText(money: m).font(.subheadline.weight(.semibold)) } else { Text("—").foregroundStyle(Theme.secondaryText).accessibilityLabel("None") }
        }
        .padding(12).accessibilityElement(children: .combine)
    }
}
