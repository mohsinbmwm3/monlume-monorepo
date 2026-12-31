import Foundation

/// Chart-ready series derived from stored snapshots plus one live point. Pure, no UI.
extension Calculators {

    struct SeriesPoint: Identifiable, Equatable {
        var id: String
        var date: Date
        var cash: Money
        var portfolio: Money
        var portfolioCost: Money
        var cardExposure: Money
        var isLive: Bool
        var netWorth: Money { cash + portfolio - cardExposure }
        var gain: Money { portfolio - portfolioCost }
    }

    /// Stored snapshots dated before `asOf`, then a live point from current balances. Nothing is interpolated.
    /// Returns [] when there is no stored history, so callers show an honest empty state instead of a single dot.
    static func history(_ d: FinanceData) -> [SeriesPoint] {
        let cal = Calendar.current
        let stored = d.snapshots
            .filter { !cal.isDate($0.date, inSameDayAs: d.asOf) && $0.date < d.asOf }
            .sorted { $0.date < $1.date }
            .map { SeriesPoint(id: $0.id, date: $0.date, cash: $0.cash, portfolio: $0.portfolio,
                               portfolioCost: $0.portfolioCost, cardExposure: $0.cardExposure, isLive: false) }
        guard !stored.isEmpty else { return [] }
        let p = portfolio(d.holdings)
        let live = SeriesPoint(id: "live", date: d.asOf, cash: d.totalCash, portfolio: p.value, portfolioCost: p.cost,
                               cardExposure: totalExposure(d.cards), isLive: true)
        return stored + [live]
    }

    /// Last `months` calendar months up to the latest point; nil = all.
    static func clip(_ points: [SeriesPoint], months: Int?) -> [SeriesPoint] {
        guard let months, let last = points.last,
              let start = Calendar.current.date(byAdding: .month, value: -months, to: last.date) else { return points }
        return points.filter { $0.date >= start }
    }

    struct Change: Equatable {
        var amount: Money
        var percent: Double?
        var since: Date
    }

    /// Change in net worth from the first to the last point of a series.
    static func netWorthChange(_ points: [SeriesPoint]) -> Change? {
        guard let first = points.first, let last = points.last, first.id != last.id else { return nil }
        let delta = last.netWorth - first.netWorth
        let pct: Double? = first.netWorth.paise > 0 ? Double(delta.paise) / Double(first.netWorth.paise) * 100 : nil
        return Change(amount: delta, percent: pct, since: first.date)
    }

    struct AllocationSlice: Identifiable, Equatable {
        var id: String { name }
        var name: String
        var value: Money
        var percent: Double
    }

    /// Share of portfolio value by asset class, largest first. Percentages sum to ~100.
    static func allocation(_ holdings: [Holding]) -> [AllocationSlice] {
        let total = holdings.map(\.value).total()
        guard total.paise > 0 else { return [] }
        return Dictionary(grouping: holdings, by: \.assetClass)
            .map { AllocationSlice(name: $0.key, value: $0.value.map(\.value).total(), percent: 0) }
            .sorted { $0.value > $1.value }
            .map { var s = $0; s.percent = Double(s.value.paise) / Double(total.paise) * 100; return s }
    }

    /// Whole days from `asOf` to `due` (negative = overdue).
    static func daysUntil(_ due: Date, from asOf: Date) -> Int {
        let cal = Calendar.current
        return cal.dateComponents([.day], from: cal.startOfDay(for: asOf), to: cal.startOfDay(for: due)).day ?? 0
    }

    enum UtilizationBand: String {
        case low = "Low", moderate = "Moderate", high = "High"
        static func of(_ percent: Double) -> UtilizationBand { percent < 30 ? .low : (percent < 70 ? .moderate : .high) }
    }

    /// Finite, padded y-domain for a chart showing exactly `values`.
    /// Handles empty, one-point, flat, negative and non-finite input. Lower bound is never above the minimum value,
    /// upper bound never below the maximum, and lower < upper always.
    static func yDomain(_ values: [Double], paddingFraction: Double = 0.15) -> ClosedRange<Double> {
        let finite = values.filter { $0.isFinite }
        guard let lo = finite.min(), let hi = finite.max() else { return 0...1 }
        let pad = max((hi - lo) * paddingFraction, abs(hi) * 0.02, 1)
        return (lo - pad)...(hi + pad)
    }
}
