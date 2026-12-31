import SwiftUI
import Charts

// MARK: Hub: Cost of credit dashboard (the extended Card Auditor)

struct AuditorView: View {
    @Environment(AppStore.self) private var store
    var cardID: String? = nil
    @State private var scope: String?
    @State private var period = Reconciliation.PeriodFilter()
    @State private var grouping: Reconciliation.Grouping = .month
    @State private var selectedBucket: String?
    @State private var didSetup = false

    var body: some View {
        Group {
            if store.data.statements.isEmpty { emptyState } else { dashboard }
        }
        .navigationTitle("Cost of credit").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Card", selection: $scope) {
                        Text("All cards").tag(String?.none)
                        ForEach(store.data.cards) { Text($0.name).tag(String?.some($0.id)) }
                    }
                } label: { Label("Card scope", systemImage: "creditcard") }
            }
        }
        .onAppear {
            guard !didSetup else { return }
            didSetup = true
            scope = cardID
            let ends = store.data.statements.map(\.periodEnd)
            period.anchor = ends.max() ?? store.data.asOf
            period.customStart = ends.min() ?? store.data.asOf
            period.customEnd = ends.max() ?? store.data.asOf
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No statements yet", systemImage: "doc.text.magnifyingglass")
        } description: {
            Text("Cost of credit is built from card statements. Import one as a PDF or CSV.")
        } actions: {
            // Demo data replaces everything, so it is only offered when there is nothing to lose.
            if store.canImport { ImportStatementButton().buttonStyle(.borderedProminent) }
            if store.isEmpty && !store.isDemo { Button("Load demo data") { store.startDemo() } }
        }
        .background(Theme.canvas)
    }

    // MARK: Dashboard

    private var dashboard: some View {
        let c = store.costOfCredit(period: period, cardID: scope, grouping: grouping)
        let pending = pendingPayments
        return FPScroll {
            PeriodBar(period: $period)
            hero(c)
            reconciliationBanner(c)
            separation(c, pending: pending)
            trend(c)
            byCard(c)
            byCategory(c)
            footnotes
        }
    }

    private func hero(_ c: Reconciliation.CostOfCredit) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Net cost of credit").font(.subheadline.weight(.medium)).foregroundStyle(Theme.secondaryText)
                Spacer()
                Text(period.label).font(.footnote.weight(.semibold)).foregroundStyle(Theme.accent)
            }
            MoneyText(money: c.charges.net).font(.system(size: 40, weight: .bold, design: .rounded))
            Text("Interest + fees + taxes − reversals, as billed on statements. Billed is not the same as paid.")
                .font(.caption).foregroundStyle(Theme.secondaryText)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { minis(c) }
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) { minis(c) }
            }
        }
        .fpCard(padding: 20)
    }

    @ViewBuilder private func minis(_ c: Reconciliation.CostOfCredit) -> some View {
        mini("Interest", c.charges.interest)
        mini("Fees", c.charges.fees)
        mini("Taxes", c.charges.taxes)
        mini("Reversals", -c.charges.reversals)
    }
    private func mini(_ title: String, _ m: Money) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(Theme.secondaryText)
            MoneyText(money: m, style: .abbreviated).font(.subheadline.weight(.semibold))
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(10)
        .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    // MARK: Reconciliation banner

    private func reconciliationBanner(_ c: Reconciliation.CostOfCredit) -> some View {
        let ok = c.statementCount > 0 && c.needsReviewCount == 0
        return NavigationLink { StatementsView(cardID: scope) } label: {
            HStack(spacing: 12) {
                Image(systemName: ok ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .font(.title3).foregroundStyle(ok ? Theme.positive : Theme.warning).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.statementCount == 0 ? "No statements in this period"
                         : ok ? "All \(c.statementCount) statements reconcile"
                         : "\(c.needsReviewCount) of \(c.statementCount) statements need review").font(.subheadline.weight(.semibold))
                    Text(bannerDetail(c)).font(.caption).foregroundStyle(Theme.secondaryText)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.secondaryText).accessibilityHidden(true)
            }
            .fpCard()
        }
        .buttonStyle(.plain)
    }

    private func bannerDetail(_ c: Reconciliation.CostOfCredit) -> String {
        var parts: [String] = []
        if c.missingStatementCount > 0 { parts.append("\(c.missingStatementCount) missing statement\(c.missingStatementCount == 1 ? "" : "s")") }
        if c.estimatedLineCount > 0 { parts.append("\(c.estimatedLineCount) estimated line\(c.estimatedLineCount == 1 ? "" : "s")") }
        if c.duplicatesExcluded > 0 { parts.append("\(c.duplicatesExcluded) duplicate\(c.duplicatesExcluded == 1 ? "" : "s") excluded") }
        return parts.isEmpty ? "Month-by-month reconciliation" : parts.joined(separator: " · ")
    }

    // MARK: Four separate things

    private var pendingPayments: Money {
        store.data.entries.filter { $0.kind == .payment && $0.provenance == .manual && (scope == nil || $0.cardID == scope) }
            .map(\.amount).total()
    }

    private func separation(_ c: Reconciliation.CostOfCredit, pending: Money) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            FPSectionHeader(title: "Four different things")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 12)], spacing: 12) {
                sep("Charges billed", c.charges.net, "On statements in this period", "doc.text")
                sep("Payments confirmed", c.confirmedPayments, "Credits shown on statements", "checkmark.circle")
                sep("Outstanding", c.outstanding, "Latest statement closing. Not period-based", "hourglass")
                sep("Future EMI principal", c.futureEMIPrincipal, "Not yet billed. Not period-based", "calendar.badge.clock")
            }
            if pending.paise > 0 {
                Label("You recorded \(store.display(pending)) in payments that don't appear on a statement yet. They're counted separately until one confirms them.",
                      systemImage: "clock.badge.questionmark")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
            }
            Label("MonLume doesn't assume a payment went toward principal, interest or fees without evidence.", systemImage: "info.circle")
                .font(.caption).foregroundStyle(Theme.secondaryText)
        }
    }

    private func sep(_ title: String, _ m: Money, _ caption: String, _ symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol).font(.caption.weight(.semibold)).foregroundStyle(Theme.secondaryText)
            MoneyText(money: m, style: .abbreviated).font(.system(.title3, design: .rounded).weight(.bold))
            Text(caption).font(.caption2).foregroundStyle(Theme.secondaryText)
        }
        .fpCard()
        .accessibilityElement(children: .combine)
    }

    // MARK: Trend

    private func trend(_ c: Reconciliation.CostOfCredit) -> some View {
        let buckets = c.byBucket
        let sel = buckets.first { $0.label == selectedBucket }
        return VStack(alignment: .leading, spacing: 12) {
            FPSectionHeader(title: "Charges over time")
            VStack(alignment: .leading, spacing: 12) {
                if buckets.isEmpty {
                    Text("No charges in this period.").font(.footnote).foregroundStyle(Theme.secondaryText)
                } else {
                    if let sel { readout(sel) }
                    chart(buckets)
                    Picker("Group by", selection: $grouping) { ForEach(Reconciliation.Grouping.allCases) { Text($0.rawValue).tag($0) } }
                        .pickerStyle(.segmented)
                    if let sel {
                        NavigationLink {
                            ChargeListView(period: bucketPeriod(sel), cardID: scope, category: nil, title: sel.label)
                        } label: {
                            Label("See charges for \(sel.label)", systemImage: "list.bullet.rectangle").font(.subheadline.weight(.semibold))
                        }
                    } else {
                        Text("Touch a bar to see its charges.").font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                }
            }
            .fpCard()
        }
    }

    private func readout(_ b: Reconciliation.BucketCost) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(b.label).font(.caption).foregroundStyle(Theme.secondaryText)
            Text("Net \(store.display(b.net)) · interest \(store.display(b.interest, .abbreviated)) · fees \(store.display(b.fees, .abbreviated)) · taxes \(store.display(b.taxes, .abbreviated))")
                .font(.footnote.weight(.semibold)).monospacedDigit()
        }
    }

    @ViewBuilder private func chart(_ buckets: [Reconciliation.BucketCost]) -> some View {
        let maxStack = buckets.map { ($0.interest + $0.fees + $0.taxes).rupees }.max() ?? 1
        let maxRev = buckets.map { $0.reversals.rupees }.max() ?? 0
        let domain = (-(maxRev * 1.15))...(max(maxStack, 1) * 1.15)
        let base = Chart {
            ForEach(buckets) { b in
                BarMark(x: .value("Period", b.label), y: .value("Amount", b.interest.rupees)).foregroundStyle(by: .value("Type", "Interest"))
                BarMark(x: .value("Period", b.label), y: .value("Amount", b.fees.rupees)).foregroundStyle(by: .value("Type", "Fees"))
                BarMark(x: .value("Period", b.label), y: .value("Amount", b.taxes.rupees)).foregroundStyle(by: .value("Type", "Taxes"))
                BarMark(x: .value("Period", b.label), y: .value("Amount", -b.reversals.rupees)).foregroundStyle(by: .value("Type", "Reversals"))
            }
        }
        .chartForegroundStyleScale(["Interest": Theme.accent, "Fees": Theme.chartSecondary,
                                    "Taxes": Theme.allocation("Gold", fallbackIndex: 0), "Reversals": Theme.positive])
        .chartXScale(domain: buckets.map(\.label))
        .chartYScale(domain: domain)
        .chartXSelection(value: $selectedBucket)
        .chartPlotStyle { $0.clipped() }
        .frame(height: 200)
        .accessibilityLabel("Charges by \(grouping.rawValue.lowercased()). " + buckets.map { "\($0.label) net \(store.spoken($0.net))" }.joined(separator: ", "))
        if store.prefs.hideBalances {
            base.chartYAxis(.hidden)
        } else {
            base.chartYAxis {
                AxisMarks(position: .leading) { v in
                    AxisGridLine().foregroundStyle(Theme.stroke)
                    AxisValueLabel {
                        if let d = v.as(Double.self) { Text(MoneyFormat.abbreviatedString(.fromDouble(d))).foregroundStyle(Theme.secondaryText) }
                    }
                }
            }
        }
    }

    /// A custom period covering exactly one chart bucket, for drill-down.
    private func bucketPeriod(_ b: Reconciliation.BucketCost) -> Reconciliation.PeriodFilter {
        let cal = Reconciliation.calendar
        let months = grouping == .month ? 1 : (grouping == .quarter ? 3 : 12)
        let next = cal.date(byAdding: .month, value: months, to: b.start) ?? b.start
        var f = Reconciliation.PeriodFilter()
        f.kind = .custom
        f.customStart = b.start
        f.customEnd = cal.date(byAdding: .day, value: -1, to: next) ?? next
        return f
    }

    // MARK: Breakdowns

    private func byCard(_ c: Reconciliation.CostOfCredit) -> some View {
        let top = c.byCard.map(\.net.paise).max() ?? 1
        return VStack(alignment: .leading, spacing: 12) {
            FPSectionHeader(title: "By card")
            if c.byCard.isEmpty {
                Text("No charges in this period.").font(.footnote).foregroundStyle(Theme.secondaryText).fpCard()
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(c.byCard.enumerated()), id: \.element.id) { i, row in
                        NavigationLink {
                            ChargeListView(period: period, cardID: row.cardID, category: nil, title: store.card(row.cardID)?.name ?? "Card")
                        } label: { shareRow(title: store.card(row.cardID)?.name ?? "Card", net: row.net,
                                            fraction: Double(max(row.net.paise, 0)) / Double(max(top, 1)),
                                            detail: "Interest \(store.display(row.interest, .abbreviated)) · fees \(store.display(row.fees, .abbreviated)) · taxes \(store.display(row.taxes, .abbreviated))") }
                            .buttonStyle(.plain)
                        if i < c.byCard.count - 1 { Divider().overlay(Theme.stroke) }
                    }
                }
                .fpCard(padding: 4)
            }
        }
    }

    private func byCategory(_ c: Reconciliation.CostOfCredit) -> some View {
        let top = c.byCategory.map(\.amount.paise).max() ?? 1
        return VStack(alignment: .leading, spacing: 12) {
            FPSectionHeader(title: "By charge type")
            if c.byCategory.isEmpty {
                Text("No charges in this period.").font(.footnote).foregroundStyle(Theme.secondaryText).fpCard()
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(c.byCategory.enumerated()), id: \.element.id) { i, row in
                        NavigationLink {
                            ChargeListView(period: period, cardID: scope, category: row.category, title: row.category.label)
                        } label: {
                            shareRow(title: row.category.label, net: row.category == .reversal ? -row.amount : row.amount,
                                     fraction: Double(row.amount.paise) / Double(max(top, 1)),
                                     detail: "\(row.count) line\(row.count == 1 ? "" : "s")", symbol: row.category.symbol)
                        }.buttonStyle(.plain)
                        if i < c.byCategory.count - 1 { Divider().overlay(Theme.stroke) }
                    }
                }
                .fpCard(padding: 4)
            }
        }
    }

    private func shareRow(title: String, net: Money, fraction: Double, detail: String, symbol: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                if let symbol { Image(systemName: symbol).frame(width: 22).foregroundStyle(Theme.accent).accessibilityHidden(true) }
                Text(title).font(.subheadline.weight(.semibold))
                Spacer(minLength: 8)
                MoneyText(money: net).font(.subheadline.weight(.semibold))
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.secondaryText).accessibilityHidden(true)
            }
            ProgressView(value: max(0, min(fraction, 1))).tint(Theme.accent).accessibilityHidden(true)
            Text(detail).font(.caption).foregroundStyle(Theme.secondaryText)
        }
        .padding(12).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var footnotes: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("How this is counted").font(.footnote.weight(.semibold))
            Text("Charges are attributed to the statement that billed them. A transaction that appears on two statements counts once, EMI conversions aren't counted as a second purchase, and opening balances carried forward aren't counted again.")
                .font(.caption).foregroundStyle(Theme.secondaryText)
            if store.isDemo { Text("Demo statements are fictional. Two are deliberately flawed to show reconciliation warnings.").font(.caption).foregroundStyle(Theme.secondaryText) }
        }
    }
}

struct PeriodBar: View {
    @Binding var period: Reconciliation.PeriodFilter
    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Period").font(.subheadline.weight(.medium))
                Spacer()
                Picker("Period", selection: $period.kind) {
                    ForEach(Reconciliation.PeriodFilter.Kind.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.menu)
            }
            switch period.kind {
            case .lifetime:
                Text("Every statement on record").font(.footnote).foregroundStyle(Theme.secondaryText).frame(maxWidth: .infinity, alignment: .leading)
            case .custom:
                DatePicker("From", selection: $period.customStart, displayedComponents: .date)
                DatePicker("To", selection: $period.customEnd, displayedComponents: .date)
            default:
                HStack {
                    Button { period = period.shifted(-1) } label: { Image(systemName: "chevron.left") }.accessibilityLabel("Previous \(period.kind.rawValue.lowercased())")
                    Spacer()
                    Text(period.label).font(.headline)
                    Spacer()
                    Button { period = period.shifted(1) } label: { Image(systemName: "chevron.right") }.accessibilityLabel("Next \(period.kind.rawValue.lowercased())")
                }
                .buttonStyle(.bordered)
            }
        }
        .fpCard()
    }
}

// MARK: Drill-down: individual statement lines

struct StatementLineRow: View {
    @Environment(AppStore.self) private var store
    let line: StatementLine
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: line.category.symbol).frame(width: 28).foregroundStyle(Theme.accent).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(line.title).font(.subheadline).lineLimit(2)
                Text("\(line.date.short) · \(store.card(line.cardID)?.name ?? "Card") · \(line.category.label)")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
                if line.provenance == .estimated || line.provenance == .unknown { ProvenanceTag(provenance: line.provenance) }
            }
            Spacer(minLength: 8)
            MoneyText(money: line.direction == .credit ? -line.amount : line.amount).font(.subheadline.weight(.semibold))
        }
        .padding(12).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct ChargeListView: View {
    @Environment(AppStore.self) private var store
    var period: Reconciliation.PeriodFilter
    var cardID: String?
    var category: StatementCategory?
    var title: String
    @State private var selected: StatementLine?

    var body: some View {
        let kept = Reconciliation.deduplicate(store.data.statements.filter { cardID == nil || $0.cardID == cardID }).kept
        let rows = kept.filter { period.contains($0.statementDate) && $0.line.category.isCharge && (category == nil || $0.line.category == category) }
            .sorted { ($0.statementDate, $0.line.date) > ($1.statementDate, $1.line.date) }
        FPScroll {
            VStack(alignment: .leading, spacing: 4) {
                Text(rows.isEmpty ? "No charges" : "\(rows.count) charge line\(rows.count == 1 ? "" : "s") · \(period.label)")
                    .font(.footnote).foregroundStyle(Theme.secondaryText)
            }
            if rows.isEmpty {
                Text("Nothing matches this filter.").font(.footnote).foregroundStyle(Theme.secondaryText).fpCard()
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.line.id) { i, r in
                        Button { selected = r.line } label: { StatementLineRow(line: r.line) }.buttonStyle(.plain)
                        if i < rows.count - 1 { Divider().overlay(Theme.stroke) }
                    }
                }
                .fpCard(padding: 4)
            }
        }
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .sheet(item: $selected) { LineEvidenceSheet(line: $0) }
    }
}

/// Source evidence for one statement line.
struct LineEvidenceSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let line: StatementLine

    var body: some View {
        let statement = store.data.statements.first { $0.id == line.statementID }
        let doc = statement.flatMap { store.source($0.sourceID) }
        let isDuplicate = Reconciliation.deduplicate(store.data.statements).duplicates.contains { $0.id == line.id && $0.statementID == line.statementID }
        let linked = statement?.lines.first { $0.id == line.linkedLineID }
        NavigationStack {
            List {
                Section("Line") {
                    LabeledContent("Description", value: line.title)
                    LabeledContent("Date", value: line.date.short)
                    LabeledContent("Category", value: line.category.label)
                    LabeledContent("Direction", value: line.direction == .debit ? "Debit (adds to balance)" : "Credit (reduces balance)")
                    MetricRow(title: "Amount", money: line.amount)
                    HStack { Text("Status"); Spacer(); ProvenanceTag(provenance: line.provenance) }
                }
                Section("Source") {
                    LabeledContent("Statement", value: statement.map { "\($0.periodStart.short) to \($0.periodEnd.short)" } ?? "Unknown")
                    LabeledContent("Document", value: doc?.title ?? "Not available")
                    LabeledContent("Location", value: line.sourceRef)
                    LabeledContent("Source ID", value: statement?.sourceID ?? "n/a")
                    if let doc { Text(doc.note).font(.footnote).foregroundStyle(Theme.secondaryText) }
                }
                if let linked {
                    Section("Linked line") {
                        LabeledContent(linked.category.label, value: linked.title)
                        MetricRow(title: "Linked amount", money: linked.amount)
                    }
                }
                Section("How it counts") {
                    Text(explanation(isDuplicate)).font(.footnote).foregroundStyle(Theme.secondaryText)
                }
            }
            .scrollContentBackground(.hidden).background(Theme.canvas)
            .navigationTitle("Evidence").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func explanation(_ duplicate: Bool) -> String {
        if duplicate { return "This line also appears on an earlier statement, so it's excluded from totals to avoid counting it twice. The original statement data is unchanged." }
        switch line.category {
        case .financeInterest, .lateFee, .emiProcessingFee, .annualFee, .forexMarkup, .otherFee, .gst:
            return "Counted once in billed charges for the statement's period. Billed, not confirmed as paid."
        case .reversal: return "Subtracted from billed charges. Only linked to a fee where the statement says so."
        case .payment: return "A confirmed payment credit on this statement. MonLume doesn't allocate it to principal, interest or fees."
        case .purchase: return "Spending. Not part of the cost of credit."
        case .refund: return "A refund credit. Tracked separately from fee reversals."
        case .emiConversion: return "Moves a purchase out of the billed balance into future EMI principal. Not a second purchase."
        case .emiInstalment: return "Billed principal for an EMI. Not spending and not a cost of credit. Its interest and fees are separate lines."
        case .adjustment: return "An adjustment on the statement. Counted in the balance, not in the cost of credit."
        }
    }
}

// MARK: Month-by-month statements and reconciliation

struct StatementsView: View {
    @Environment(AppStore.self) private var store
    var cardID: String?

    var body: some View {
        let results = Reconciliation.reconcile(store.data.statements)
        let byID = Dictionary(uniqueKeysWithValues: results.map { ($0.statementID, $0) })
        let cards = store.data.cards.filter { c in (cardID == nil || c.id == cardID) && store.data.statements.contains { $0.cardID == c.id } }
        FPScroll {
            Text("Each statement is checked: opening + debits − credits should equal the printed closing balance, and each opening should match the previous closing. Differences are shown, never smoothed over.")
                .font(.footnote).foregroundStyle(Theme.secondaryText)
            ForEach(cards) { card in
                let stmts = store.data.statements.filter { $0.cardID == card.id }.sorted { $0.periodEnd > $1.periodEnd }
                VStack(alignment: .leading, spacing: 12) {
                    FPSectionHeader(title: card.name, detail: "\(stmts.count) statements")
                    VStack(spacing: 0) {
                        ForEach(Array(stmts.enumerated()), id: \.element.id) { i, s in
                            if let r = byID[s.id] {
                                NavigationLink { StatementDetailView(statementID: s.id) } label: { statementRow(s, r) }.buttonStyle(.plain)
                                if r.missingMonthsBefore > 0 { Divider().overlay(Theme.stroke); gapRow(before: s, count: r.missingMonthsBefore, difference: r.gapDifference) }
                                if i < stmts.count - 1 { Divider().overlay(Theme.stroke) }
                            }
                        }
                    }
                    .fpCard(padding: 4)
                }
            }
            CloudReconciliationSection(cardID: cardID)
        }
        .navigationTitle("Statements").navigationBarTitleDisplayMode(.inline)
    }

    private func statementRow(_ s: Statement, _ r: Reconciliation.Result) -> some View {
        HStack(spacing: 12) {
            StatusBadge(status: r.status, compact: true)
            VStack(alignment: .leading, spacing: 2) {
                Text(s.periodEnd.formatted(.dateTime.month(.wide).year())).font(.subheadline.weight(.semibold))
                Text(r.status == .reconciled ? "Closing \(store.display(r.printedClosing))" : r.status.label)
                    .font(.caption).foregroundStyle(r.status.needsReview ? Theme.warning : Theme.secondaryText)
            }
            Spacer(minLength: 8)
            if r.closingDifference.paise != 0 {
                VStack(alignment: .trailing, spacing: 0) {
                    Text("Difference").font(.caption2).foregroundStyle(Theme.secondaryText)
                    MoneyText(money: r.closingDifference).font(.caption.weight(.semibold)).foregroundStyle(Theme.warning)
                }
            }
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.secondaryText).accessibilityHidden(true)
        }
        .padding(12).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// Placeholder for statements that should exist between two present ones.
    private func gapRow(before s: Statement, count: Int, difference: Money?) -> some View {
        let cal = Reconciliation.calendar
        let first = cal.date(byAdding: .month, value: -count, to: s.periodEnd) ?? s.periodEnd
        let label = count == 1 ? first.formatted(.dateTime.month(.wide).year()) : "\(count) months before \(s.periodEnd.formatted(.dateTime.month(.wide).year()))"
        return HStack(spacing: 12) {
            Image(systemName: "calendar.badge.exclamationmark").foregroundStyle(Theme.warning).frame(width: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(label): statement missing").font(.subheadline.weight(.semibold))
                if let difference {
                    Text("Balance moved by \(store.display(difference)) across the gap. Charges in it are unknown, so totals may be understated.")
                        .font(.caption).foregroundStyle(Theme.secondaryText)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .accessibilityElement(children: .combine)
    }
}

struct StatusBadge: View {
    var status: Reconciliation.Status
    var compact = false
    var body: some View {
        let tint: Color = status == .reconciled ? Theme.positive : (status == .estimated ? Theme.chartSecondary : Theme.warning)
        if compact {
            Image(systemName: status.symbol).foregroundStyle(tint).frame(width: 28).accessibilityLabel(status.label)
        } else {
            Pill(text: status.label, symbol: status.symbol, tint: tint)
        }
    }
}

struct StatementDetailView: View {
    @Environment(AppStore.self) private var store
    let statementID: String
    @State private var selected: StatementLine?

    var body: some View {
        if let s = store.data.statements.first(where: { $0.id == statementID }),
           let r = Reconciliation.reconcile(store.data.statements).first(where: { $0.statementID == statementID }) {
            let t = r.totals
            let doc = store.source(s.sourceID)
            FPScroll {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(s.periodEnd.formatted(.dateTime.month(.wide).year())).font(.title3.weight(.semibold))
                        Spacer()
                        StatusBadge(status: r.status)
                    }
                    Text("\(store.card(s.cardID)?.name ?? "Card") · \(s.periodStart.short) to \(s.periodEnd.short)")
                        .font(.footnote).foregroundStyle(Theme.secondaryText)
                    ForEach(r.issues, id: \.self) { issue in
                        Label(issue, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(Theme.warning)
                    }
                }
                .fpCard(padding: 20)

                VStack(alignment: .leading, spacing: 12) {
                    FPSectionHeader(title: "Reconciliation")
                    VStack(spacing: 0) {
                        row("Opening balance", t.opening, sign: nil, bold: true, note: "As printed")
                        ForEach(waterfall(t), id: \.0) { item in
                            Divider().overlay(Theme.stroke)
                            row(item.0, item.1, sign: item.2, note: item.3)
                        }
                        Divider().overlay(Theme.stroke)
                        row("Computed closing", t.computedClosing, sign: nil, bold: true, note: "Opening + debits − credits")
                        Divider().overlay(Theme.stroke)
                        row("Printed closing", r.printedClosing, sign: nil, bold: true, note: "As printed on the statement")
                        Divider().overlay(Theme.stroke)
                        row("Difference", r.closingDifference, sign: nil, bold: true,
                            note: r.closingDifference.paise == 0 ? "Statement totals match" : "Printed minus computed. Unexplained")
                    }
                    .fpCard(padding: 4)
                    if let od = r.openingDifference {
                        Label(od.paise == 0 ? "Opening balance matches the previous statement's closing." : "Opening balance differs from the previous closing by \(store.display(od)).",
                              systemImage: od.paise == 0 ? "link" : "link.badge.plus")
                            .font(.caption).foregroundStyle(od.paise == 0 ? Theme.secondaryText : Theme.warning)
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    FPSectionHeader(title: "Source")
                    VStack(alignment: .leading, spacing: 6) {
                        Text(doc?.title ?? "Source document not available").font(.subheadline.weight(.semibold))
                        Text("Source ID \(s.sourceID)" + (s.dueDate.map { " · due \($0.short)" } ?? "")).font(.caption).foregroundStyle(Theme.secondaryText)
                        ProvenanceTag(provenance: s.provenance)
                        Text("Original statement data is kept as received. Corrections would be stored separately.")
                            .font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                    .fpCard()
                }

                VStack(alignment: .leading, spacing: 12) {
                    FPSectionHeader(title: "Lines", detail: "\(s.lines.count)")
                    VStack(spacing: 0) {
                        ForEach(Array(s.lines.sorted { $0.date < $1.date }.enumerated()), id: \.element.id) { i, l in
                            Button { selected = l } label: { StatementLineRow(line: l) }.buttonStyle(.plain)
                            if i < s.lines.count - 1 { Divider().overlay(Theme.stroke) }
                        }
                    }
                    .fpCard(padding: 4)
                }
            }
            .navigationTitle("Statement").navigationBarTitleDisplayMode(.inline)
            .sheet(item: $selected) { LineEvidenceSheet(line: $0) }
        } else {
            ContentUnavailableView("Statement not found", systemImage: "doc.text")
        }
    }

    /// (title, amount, sign "+" / "−", note). Zero rows are omitted.
    private func waterfall(_ t: Reconciliation.StatementTotals) -> [(String, Money, String?, String?)] {
        let items: [(String, Money, String, String?)] = [
            ("Purchases", t.purchases, "+", nil),
            ("Finance interest", t.interest, "+", "Billed"),
            ("Fees", t.fees, "+", "Billed"),
            ("Taxes", t.taxes, "+", "Billed"),
            ("EMI instalments", t.emiInstalments, "+", "Principal billed"),
            ("Adjustments (debit)", t.adjustmentsDebit, "+", nil),
            ("Payments", t.payments, "−", "Confirmed on statement"),
            ("Refunds", t.refunds, "−", nil),
            ("Reversals", t.reversals, "−", "Fee and charge reversals"),
            ("EMI conversions", t.emiConversions, "−", "Moved to future EMI principal"),
            ("Adjustments (credit)", t.adjustmentsCredit, "−", nil),
        ]
        return items.filter { $0.1.paise != 0 }.map { ($0.0, $0.1, Optional($0.2), $0.3) }
    }

    private func row(_ title: String, _ m: Money, sign: String?, bold: Bool = false, note: String? = nil) -> some View {
        HStack(spacing: 10) {
            Text(sign ?? " ").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.secondaryText).frame(width: 14).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(bold ? .bold : .regular))
                if let note { Text(note).font(.caption).foregroundStyle(Theme.secondaryText) }
            }
            Spacer(minLength: 8)
            MoneyText(money: m).font(.subheadline.weight(.semibold))
        }
        .padding(12)
        .accessibilityElement(children: .combine)
    }
}
