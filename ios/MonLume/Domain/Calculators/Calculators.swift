import Foundation

/// Pure financial calculators. No UI, no persistence.
enum Calculators {

    // MARK: Cards

    static func totalExposure(_ cards: [CardAccount]) -> Money { cards.map(\.exposure).total() }

    /// Total limit only if every card has a known limit; otherwise nil (unknown is not zero).
    static func totalKnownLimit(_ cards: [CardAccount]) -> Money? {
        guard !cards.isEmpty, cards.allSatisfy({ $0.limit != nil }) else { return nil }
        return cards.compactMap(\.limit).total()
    }

    /// Percent (0...). nil when limit is unknown or not positive.
    static func utilization(exposure: Money, limit: Money?) -> Double? {
        guard let limit, limit.paise > 0 else { return nil }
        return Double(exposure.paise) / Double(limit.paise) * 100
    }

    // MARK: Audit

    struct AuditSummary: Equatable {
        var interest: Money
        var fees: Money
        var taxes: Money
        var reversals: Money
        /// interest + fees + taxes - linked reversals. Billed, not necessarily paid.
        var net: Money { interest + fees + taxes - reversals }
    }

    static func audit(_ entries: [LedgerEntry]) -> AuditSummary {
        func sum(_ k: EntryKind) -> Money { entries.filter { $0.kind == k }.map(\.amount).total() }
        return AuditSummary(interest: sum(.interest), fees: sum(.fee), taxes: sum(.tax), reversals: sum(.reversal))
    }

    // MARK: EMI

    /// payment = P·r·(1+r)^n / ((1+r)^n − 1); zero-rate branch P/n. nil for invalid input.
    static func emiPayment(principal: Double, annualRatePercent: Double, months: Int) -> Double? {
        guard principal > 0, months > 0, annualRatePercent >= 0 else { return nil }
        let r = annualRatePercent / 12 / 100
        if r == 0 { return principal / Double(months) }
        let g = pow(1 + r, Double(months))
        return principal * r * g / (g - 1)
    }

    struct EMIAnalysis: Equatable {
        var monthlyPayment: Money
        var remainingScheduledPayments: Money
        var remainingInterest: Money
        /// Remaining scheduled payments − closure quote. Negative is allowed. nil without a quote.
        var estimatedSaving: Money?
    }

    static func analyse(_ plan: EMIPlan) -> EMIAnalysis? {
        guard let pmt = emiPayment(principal: plan.remainingPrincipal.rupees,
                                   annualRatePercent: plan.annualRatePercent,
                                   months: plan.monthsRemaining) else { return nil }
        let total = Money.fromDouble(pmt * Double(plan.monthsRemaining))
        return EMIAnalysis(
            monthlyPayment: .fromDouble(pmt),
            remainingScheduledPayments: total,
            remainingInterest: total - plan.remainingPrincipal,
            estimatedSaving: plan.closureQuote.map { total - $0 })
    }

    struct AmortRow: Identifiable, Equatable {
        var id: Int { month }
        var month: Int
        var interest: Money
        var principal: Money
        var balance: Money
    }

    static func amortization(principal: Double, annualRatePercent: Double, months: Int) -> [AmortRow] {
        guard let pmt = emiPayment(principal: principal, annualRatePercent: annualRatePercent, months: months) else { return [] }
        let r = annualRatePercent / 12 / 100
        var balance = principal
        var rows: [AmortRow] = []
        for m in 1...months {
            let interest = balance * r
            let prin = min(pmt - interest, balance)
            balance = max(balance - prin, 0)
            rows.append(AmortRow(month: m, interest: .fromDouble(interest), principal: .fromDouble(prin), balance: .fromDouble(balance)))
        }
        return rows
    }

    // MARK: Roadmap (simplified, not a payoff date)

    struct Funding: Equatable {
        var projectedFunds: Money
        var exposure: Money
        var difference: Money          // projected − exposure; negative = shortfall
        var isShortfall: Bool { difference.isNegative }
    }

    /// cash − reserve + months·(salary − expenses) + bonus (if included), compared with card exposure.
    /// Ignores further interest, fees and timing.
    static func funding(cash: Money, exposure: Money, plan: PlanAssumptions, includeBonus: Bool? = nil) -> Funding {
        let bonus = (includeBonus ?? plan.includeBonus) ? plan.oneTimeBonus : .zero
        let monthly = plan.monthlyNetSalary - plan.monthlyNonCardExpenses
        let projected = cash - plan.cashReserve + Money(paise: monthly.paise * Int64(plan.months)) + bonus
        return Funding(projectedFunds: projected, exposure: exposure, difference: projected - exposure)
    }

    // MARK: Purchase simulator

    struct PurchaseOption: Identifiable, Equatable {
        var id: String
        var title: String
        var upfront: Money
        var monthly: Money?
        var months: Int
        var totalCost: Money
    }

    /// `discountPercent` applies to cash only. `feePercent` (processing) and `gstPercent` (on interest+fee) apply to EMI.
    static func purchaseOptions(price: Money, annualRatePercent: Double, months: Int, feePercent: Double,
                                gstPercent: Double, cashDiscountPercent: Double, subsidisedRatePercent: Double) -> [PurchaseOption] {
        let cash = Money.fromDouble(price.rupees * (1 - cashDiscountPercent / 100))
        var out = [PurchaseOption(id: "cash", title: "Pay in cash", upfront: cash, monthly: nil, months: 0, totalCost: cash)]
        func emi(_ id: String, _ title: String, rate: Double) -> PurchaseOption? {
            guard let pmt = emiPayment(principal: price.rupees, annualRatePercent: rate, months: months) else { return nil }
            let interest = pmt * Double(months) - price.rupees
            let fee = price.rupees * feePercent / 100
            let gst = (interest + fee) * gstPercent / 100
            let total = price.rupees + interest + fee + gst
            // Fee and GST are billed with the first statement; shown inside total, not spread.
            return PurchaseOption(id: id, title: title, upfront: .zero, monthly: .fromDouble(pmt), months: months, totalCost: .fromDouble(total))
        }
        if let o = emi("emi", "Regular EMI", rate: annualRatePercent) { out.append(o) }
        if let o = emi("subsidised", "Merchant-subsidised EMI", rate: subsidisedRatePercent) { out.append(o) }
        return out
    }

    // MARK: Investments

    struct PortfolioSummary: Equatable {
        var value: Money
        var cost: Money
        var gain: Money { value - cost }
        /// nil when cost is not positive.
        var absoluteReturnPercent: Double? {
            cost.paise > 0 ? Double(gain.paise) / Double(cost.paise) * 100 : nil
        }
    }

    static func portfolio(_ holdings: [Holding]) -> PortfolioSummary {
        PortfolioSummary(value: holdings.map(\.value).total(), cost: holdings.map(\.cost).total())
    }

    struct DatedFlow { var date: Date; var amount: Double }   // outflow negative, terminal value positive

    /// XIRR as a percent, or nil if flows are insufficient or the solver fails. Needs ≥1 negative and ≥1 positive flow.
    static func xirr(_ flows: [DatedFlow]) -> Double? {
        guard flows.count >= 2,
              flows.contains(where: { $0.amount < 0 }),
              flows.contains(where: { $0.amount > 0 }) else { return nil }
        let sorted = flows.sorted { $0.date < $1.date }
        let t0 = sorted[0].date
        func npv(_ r: Double) -> Double {
            sorted.reduce(0) { acc, f in
                let years = f.date.timeIntervalSince(t0) / (365 * 86400)
                return acc + f.amount / pow(1 + r, years)
            }
        }
        var lo = -0.99, hi = 10.0
        guard npv(lo) * npv(hi) < 0 else { return nil }
        for _ in 0..<200 {
            let mid = (lo + hi) / 2
            if npv(lo) * npv(mid) <= 0 { hi = mid } else { lo = mid }
        }
        return ((lo + hi) / 2) * 100
    }

    // MARK: Net worth

    struct NetWorth: Equatable {
        var cash: Money
        var portfolio: Money
        var cardExposure: Money
        var known: Money { cash + portfolio - cardExposure }
    }

    static func netWorth(_ d: FinanceData) -> NetWorth {
        NetWorth(cash: d.totalCash, portfolio: portfolio(d.holdings).value, cardExposure: totalExposure(d.cards))
    }

    // MARK: Payments (transfer, not spending)

    /// Applies a card payment once: reduces billed balance (then posted unbilled) and cash, or the bank account it was paid from. An
    /// imported balance isn't edited: the account gets a new, calculated balance. Returns false if invalid.
    @discardableResult
    static func applyPayment(_ amount: Money, toCard cardID: String, from accountID: String? = nil, date: Date = Date(), in d: inout FinanceData) -> Bool {
        let balance = accountID.map { d.latestBalance($0) }
        guard amount.paise > 0, amount <= (balance.map { $0?.amount ?? .zero } ?? d.cash),
              let i = d.cards.firstIndex(where: { $0.id == cardID }) else { return false }
        var remaining = amount
        let fromBilled = min(remaining, d.cards[i].remainingBilled)
        d.cards[i].remainingBilled -= fromBilled
        remaining -= fromBilled
        let fromPosted = min(remaining, d.cards[i].postedUnbilled)
        d.cards[i].postedUnbilled -= fromPosted
        remaining -= fromPosted
        guard remaining.paise == 0 else {       // would overpay: revert
            d.cards[i].remainingBilled += fromBilled
            d.cards[i].postedUnbilled += fromPosted
            return false
        }
        if let accountID, let b = balance ?? nil {
            d.balances.append(AccountBalance(id: "bal-" + UUID().uuidString, accountID: accountID, asOf: max(date, b.asOf.addingTimeInterval(1)), amount: b.amount - amount,
                                             provenance: .estimated, sourceID: "manual", adjustment: -amount))
        } else { d.cash -= amount }
        return true
    }
}
