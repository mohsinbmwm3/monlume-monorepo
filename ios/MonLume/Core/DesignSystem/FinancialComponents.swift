import SwiftUI
import Charts

// MARK: Layout scaffolding

/// Themed scrolling dashboard. Content is bounded for iPad; grids inside adapt to width.
struct FPScroll<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        ScrollView {
            // Not lazy: with a lazy grid inside, scrolling could make SwiftUI re-measure forever and freeze the app. Pages have few sections.
            VStack(alignment: .leading, spacing: 24) { content() }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 32)
                .frame(maxWidth: 920).frame(maxWidth: .infinity)
        }
        .background(Theme.canvas.ignoresSafeArea())
    }
}

struct FPCardStyle: ViewModifier {
    var padding: CGFloat = 16
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).strokeBorder(Theme.stroke, lineWidth: 1))
    }
}
extension View { func fpCard(padding: CGFloat = 16) -> some View { modifier(FPCardStyle(padding: padding)) } }

struct FPSectionHeader: View {
    var title: String
    var detail: String? = nil
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title3.weight(.semibold))
            Spacer()
            if let detail { Text(detail).font(.footnote).foregroundStyle(Theme.secondaryText) }
        }
        .accessibilityAddTraits(.isHeader)
    }
}

struct Pill: View {
    var text: String
    var symbol: String? = nil
    var tint: Color = Theme.accent
    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).imageScale(.small) }
            Text(text).lineLimit(1)
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(tint.opacity(0.16), in: Capsule())
        .foregroundStyle(tint)
    }
}

/// Compact metric tile: icon, title, amount, caption.
struct StatTile: View {
    @Environment(AppStore.self) private var store
    var title: String
    var symbol: String
    var money: Money
    var caption: String
    var tint: Color = Theme.accent
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol).font(.subheadline.weight(.medium)).foregroundStyle(Theme.secondaryText)
            MoneyText(money: money, style: .abbreviated).font(.system(.title2, design: .rounded).weight(.bold))
            Text(caption).font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(2)
        }
        .fpCard()
        .overlay(alignment: .topTrailing) {
            Circle().fill(tint.opacity(0.9)).frame(width: 8, height: 8).padding(14).accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }
}

struct InsightCard: View {
    var symbol: String
    var tint: Color
    var title: String
    var message: String
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.title3).foregroundStyle(tint)
                .frame(width: 36, height: 36).background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                Text(message).font(.footnote).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.secondaryText).accessibilityHidden(true)
        }
        .fpCard()
        .accessibilityElement(children: .combine)
    }
}

// MARK: Charts

enum ChartRange: String, CaseIterable, Identifiable {
    case threeM = "3M", sixM = "6M", all = "All"
    var id: String { rawValue }
    var months: Int? { self == .threeM ? 3 : (self == .sixM ? 6 : nil) }
}

/// Interactive history chart over stored snapshots plus the live point. Hides values when balances are hidden.
/// The fill is drawn from the lower edge of the visible y-domain (not from zero) and clipped to the plot,
/// so it can never spill into neighbouring content.
struct HistoryChart: View {
    @Environment(AppStore.self) private var store
    var points: [Calculators.SeriesPoint]
    var primary: KeyPath<Calculators.SeriesPoint, Money>
    var primaryName: String
    var secondary: KeyPath<Calculators.SeriesPoint, Money>? = nil
    var secondaryName: String = ""
    var height: CGFloat = 150
    @Binding var range: ChartRange
    @State private var selected: Date?

    var body: some View {
        let pts = Calculators.clip(points, months: range.months)
        let sel = nearest(pts)
        let shown = sel ?? pts.last
        let domain = self.domain(pts)
        VStack(alignment: .leading, spacing: 10) {
            if let shown { readout(shown, isSelection: sel != nil) }
            Chart {
                ForEach(pts) { p in
                    AreaMark(x: .value("Date", p.date),
                             yStart: .value("Baseline", domain.lowerBound),
                             yEnd: .value(primaryName, p[keyPath: primary].rupees),
                             series: .value("Series", "area"))
                        .foregroundStyle(LinearGradient(colors: [Theme.accent.opacity(0.20), Theme.accent.opacity(0.02)],
                                                        startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("Date", p.date), y: .value(primaryName, p[keyPath: primary].rupees), series: .value("Series", "primary"))
                        .foregroundStyle(Theme.accent)
                        .lineStyle(StrokeStyle(lineWidth: 2.25, lineCap: .round))
                        .interpolationMethod(.monotone)
                    if let secondary {
                        LineMark(x: .value("Date", p.date), y: .value(secondaryName, p[keyPath: secondary].rupees), series: .value("Series", "secondary"))
                            .foregroundStyle(Theme.chartSecondary)
                            .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                            .interpolationMethod(.monotone)
                    }
                }
                if let shown {
                    if sel != nil {
                        RuleMark(x: .value("Date", shown.date)).foregroundStyle(Theme.secondaryText.opacity(0.4))
                    }
                    PointMark(x: .value("Date", shown.date), y: .value(primaryName, shown[keyPath: primary].rupees))
                        .symbolSize(70).foregroundStyle(Theme.accent)
                }
            }
            .chartYScale(domain: domain)
            .chartYAxis(.hidden)
            .chartXSelection(value: $selected)
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                    AxisValueLabel(format: .dateTime.month(.abbreviated)).foregroundStyle(Theme.secondaryText)
                }
            }
            .chartPlotStyle { plot in plot.clipped() }      // marks can't draw outside the plot area
            .frame(height: height)
            .clipped()                                       // safeguard at the chart frame
            .accessibilityLabel(summary(pts))

            if secondary != nil { legend }

            Picker("Range", selection: $range) { ForEach(ChartRange.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented)
        }
    }

    private var legend: some View {
        HStack(spacing: 16) {
            HStack(spacing: 6) {
                Capsule().fill(Theme.accent).frame(width: 16, height: 3)
                Text(primaryName)
            }
            HStack(spacing: 6) {
                HStack(spacing: 2) { ForEach(0..<3, id: \.self) { _ in Capsule().fill(Theme.chartSecondary).frame(width: 4, height: 3) } }
                Text(secondaryName)
            }
        }
        .font(.caption).foregroundStyle(Theme.secondaryText)
        .accessibilityHidden(true)
    }

    private func readout(_ p: Calculators.SeriesPoint, isSelection: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text((isSelection ? "" : "Today · ") + p.date.short).font(.caption).foregroundStyle(Theme.secondaryText)
            HStack(spacing: 12) {
                Text("\(primaryName) \(store.display(p[keyPath: primary]))").font(.footnote.weight(.semibold)).monospacedDigit()
                if let secondary {
                    Text("\(secondaryName) \(store.display(p[keyPath: secondary]))").font(.footnote).foregroundStyle(Theme.secondaryText).monospacedDigit()
                }
            }
            .lineLimit(1).minimumScaleFactor(0.7)
        }
    }

    private func nearest(_ pts: [Calculators.SeriesPoint]) -> Calculators.SeriesPoint? {
        guard let selected else { return nil }
        return pts.min { abs($0.date.timeIntervalSince(selected)) < abs($1.date.timeIntervalSince(selected)) }
    }

    /// Covers every value drawn: the primary line and, if present, the comparison line.
    private func domain(_ pts: [Calculators.SeriesPoint]) -> ClosedRange<Double> {
        var values = pts.map { $0[keyPath: primary].rupees }
        if let secondary { values += pts.map { $0[keyPath: secondary].rupees } }
        return Calculators.yDomain(values)
    }

    private func summary(_ pts: [Calculators.SeriesPoint]) -> String {
        guard let first = pts.first, let last = pts.last else { return "No history" }
        if store.prefs.hideBalances { return "\(primaryName) history chart from \(first.date.short) to \(last.date.short). Values hidden." }
        return "\(primaryName) history chart. \(MoneyFormat.fullString(first[keyPath: primary])) on \(first.date.short) to \(MoneyFormat.fullString(last[keyPath: primary])) on \(last.date.short)."
    }
}

/// Shown instead of a chart when there is no stored history. Never plots a single invented point.
struct NoHistoryView: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("History builds over time", systemImage: "chart.line.uptrend.xyaxis").font(.subheadline.weight(.semibold))
            Text("Save a snapshot of your balances now, and again on other days. The trend appears once there are two dates.")
                .font(.footnote).foregroundStyle(Theme.secondaryText)
            Button("Save today's snapshot") { store.saveSnapshot() }.buttonStyle(.bordered).controlSize(.small)
        }
    }
}

// MARK: Credit card visuals

struct CardPalette {
    static let gradients: [[Color]] = [
        [Color(hex: 0x2B24A6), Color(hex: 0x5B4BD6)],
        [Color(hex: 0x1E1B5E), Color(hex: 0x4A43C4)],
        [Color(hex: 0x3A2A8F), Color(hex: 0x7A5BE0)],
        [Color(hex: 0x152B6B), Color(hex: 0x3558CC)],
    ]
    static func gradient(_ index: Int) -> LinearGradient {
        LinearGradient(colors: gradients[index % gradients.count], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// Utilisation presented as a labelled bar with a text band, so meaning never relies on colour alone.
struct UtilizationMeter: View {
    var percent: Double?
    var onDark = false
    var body: some View {
        if let percent {
            let band = Calculators.UtilizationBand.of(percent)
            VStack(alignment: .leading, spacing: 6) {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill((onDark ? Color.white : Theme.accent).opacity(0.22))
                        Capsule().fill(fill(band)).frame(width: max(8, g.size.width * min(percent, 100) / 100))
                    }
                }
                .frame(height: 8)
                HStack(spacing: 4) {
                    Image(systemName: band == .high ? "exclamationmark.triangle.fill" : (band == .moderate ? "minus.circle.fill" : "checkmark.circle.fill")).imageScale(.small)
                    Text("\(MoneyFormat.percent(percent, digits: 0)) used · \(band.rawValue)")
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(onDark ? Color.white : Theme.secondaryText)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Utilisation \(MoneyFormat.percent(percent, digits: 0)), \(band.rawValue)")
        } else {
            Label("Limit unknown", systemImage: "questionmark.circle").font(.caption.weight(.semibold))
                .foregroundStyle(onDark ? Color.white : Theme.secondaryText)
        }
    }
    private func fill(_ band: Calculators.UtilizationBand) -> Color {
        if onDark { return band == .high ? Color(hex: 0xFFB36B) : .white }
        return band == .high ? Theme.warning : Theme.accent
    }
}

/// Large ring for overall utilisation.
struct UtilizationRing: View {
    var percent: Double?
    var body: some View {
        ZStack {
            Circle().stroke(Theme.accent.opacity(0.18), lineWidth: 12)
            if let percent {
                Circle().trim(from: 0, to: min(percent, 100) / 100)
                    .stroke(Theme.accent, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                VStack(spacing: 0) {
                    Text(MoneyFormat.percent(percent, digits: 0)).font(.system(.title3, design: .rounded).weight(.bold))
                    Text("used").font(.caption2).foregroundStyle(Theme.secondaryText)
                }
            } else {
                Text("n/a").font(.footnote).foregroundStyle(Theme.secondaryText)
            }
        }
        .frame(width: 92, height: 92)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(percent.map { "Overall utilisation \(MoneyFormat.percent($0, digits: 0))" } ?? "Overall utilisation unknown")
    }
}

/// A distinct card summary. Text is white on a deliberately dark gradient in both appearances.
struct CardTile: View {
    @Environment(AppStore.self) private var store
    var card: CardAccount
    var index: Int
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(card.name, systemImage: "creditcard.fill").font(.subheadline.weight(.semibold)).lineLimit(1)
                Spacer()
                if card.provenance == .demo { Text("DEMO").font(.caption2.weight(.bold)).opacity(0.8) }
            }
            VStack(alignment: .leading, spacing: 2) {
                MoneyText(money: card.exposure).font(.system(.title, design: .rounded).weight(.bold))
                Text(limitText).font(.caption).opacity(0.85)
            }
            UtilizationMeter(percent: Calculators.utilization(exposure: card.exposure, limit: card.limit), onDark: true)
            HStack {
                Text("Billed \(store.display(card.remainingBilled, .abbreviated))")
                Spacer()
                if let due = card.dueDate { Text("Due \(due.short)") }
            }
            .font(.caption.weight(.medium)).opacity(0.9)
        }
        .foregroundStyle(.white)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CardPalette.gradient(index), in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
    private var limitText: String {
        card.limit.map { "of \(store.display($0, .abbreviated)) limit" } ?? "Limit unknown"
    }
}
