import Foundation

struct AssistantAnswer: Identifiable {
    let id = UUID()
    var text: String
    var sources: [String]          // source IDs or formula names
    var limitations: String?
}

/// Replaceable later by an on-device or consented cloud provider (Milestone C).
protocol AssistantProvider {
    func answer(_ question: String, store: AppStore) -> AssistantAnswer
}

/// Deterministic, offline. Answers only from calculators; says so when it cannot answer.
struct DemoAssistant: AssistantProvider {
    static let suggestions = [
        "What is my card exposure?",
        "What did card charges cost me?",
        "Can I clear my cards by March?",
        "How are my investments doing?",
    ]

    func answer(_ question: String, store: AppStore) -> AssistantAnswer {
        let q = question.lowercased()
        let d = store.data
        if store.isEmpty {
            return AssistantAnswer(text: "There is no financial data yet, so I can't answer that. Load the demo data or add a card in Cards.",
                                   sources: [], limitations: "No records available.")
        }
        if q.contains("exposure") || q.contains("utili") || q.contains("owe") {
            let e = store.exposure
            let limit = Calculators.totalKnownLimit(d.cards)
            let u = Calculators.utilization(exposure: e, limit: limit)
            let uText = u.map { MoneyFormat.percent($0) } ?? "unknown (a card limit is missing)"
            return AssistantAnswer(
                text: "Your card exposure is \(store.display(e)): remaining billed plus posted unbilled plus future EMI principal across \(d.cards.count) cards. Utilisation, treating limits as independent, is \(uText).",
                sources: ["formula: exposure = billed + unbilled + future EMI principal"] + d.cards.map(\.name),
                limitations: "Pending items are shown separately and not counted. Shared limits are not modelled.")
        }
        if q.contains("charge") || q.contains("interest") || q.contains("fee") || q.contains("audit") {
            let a = Calculators.audit(d.entries)
            return AssistantAnswer(
                text: "Billed net charges are \(store.display(a.net)): interest \(store.display(a.interest)), fees \(store.display(a.fees)), taxes \(store.display(a.taxes)), less reversals \(store.display(a.reversals)). These are billed amounts, not confirmed payments.",
                sources: Array(Set(d.entries.filter { $0.kind.isCharge }.map(\.sourceID))).sorted(),
                limitations: "Demo statements. A charge counts as billed, not paid, without payment allocation evidence.")
        }
        if q.contains("march") || q.contains("debt") || q.contains("clear") || q.contains("bonus") {
            let f = store.funding
            let without = Calculators.funding(cash: d.totalCash, exposure: store.exposure, plan: d.plan, includeBonus: false)
            let with = Calculators.funding(cash: d.totalCash, exposure: store.exposure, plan: d.plan, includeBonus: true)
            func line(_ x: Calculators.Funding) -> String {
                x.isShortfall ? "a shortfall of \(store.display(-x.difference))" : "a surplus of \(store.display(x.difference))"
            }
            _ = f
            return AssistantAnswer(
                text: "Under a simplified \(d.plan.months)-month projection, funds minus card exposure give \(line(with)) with the bonus and \(line(without)) without it. This is a funding comparison, not a verified payoff date.",
                sources: ["formula: cash − reserve + months × (salary − expenses) + bonus", "Plan assumptions"],
                limitations: "Ignores future interest, fees, timing, and any unentered obligations.")
        }
        if q.contains("invest") || q.contains("portfolio") || q.contains("return") || q.contains("fund") {
            let p = store.portfolio
            let r = p.absoluteReturnPercent.map { MoneyFormat.percent($0) } ?? "unavailable"
            return AssistantAnswer(
                text: "Your portfolio is valued at \(store.display(p.value)) against a cost of \(store.display(p.cost)): a gain of \(store.display(p.gain)) (\(r)). Annualised return (XIRR) is unavailable because dated cash flows haven't been entered.",
                sources: d.holdings.map(\.name),
                limitations: "Valuations are as-of the dates shown, not live market prices. This is not investment advice.")
        }
        return AssistantAnswer(
            text: "I can't answer that yet. This version answers only questions about card exposure, card charges, the debt-free comparison and investment returns, using your saved records.",
            sources: [], limitations: "Deterministic demo assistant. No cloud AI is connected.")
    }
}
