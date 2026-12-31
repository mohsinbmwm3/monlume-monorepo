import Foundation

enum Provenance: String, Codable, CaseIterable {
    case demo, verified, manual, estimated, unknown
    var label: String {
        switch self {
        case .demo: "Demo data"
        case .verified: "Verified"
        case .manual: "Entered by you"
        case .estimated: "Estimated"
        case .unknown: "Unknown"
        }
    }
}

struct CardAccount: Identifiable, Hashable, Codable {
    var id: String
    var name: String
    var limit: Money?                 // nil = unknown, never treated as zero
    var remainingBilled: Money
    var postedUnbilled: Money
    var futureEMIPrincipal: Money     // disjoint from the two fields above
    var pending: Money
    var dueDate: Date?
    var provenance: Provenance
    /// Learned from the first statement imported to this card, to recognise the next one. Never the full number.
    var issuer: Issuer? = nil
    var lastFour: String? = nil

    /// remaining billed + posted unbilled + future unbilled principal. Pending is shown separately.
    var exposure: Money { remainingBilled + postedUnbilled + futureEMIPrincipal }
    var available: Money? { limit.map { $0 - exposure } }
}

enum EntryKind: String, Codable, CaseIterable {
    case purchase, interest, fee, tax, reversal, payment, emiConversion, refund
    var label: String {
        switch self {
        case .purchase: "Purchase"
        case .interest: "Interest"
        case .fee: "Fee"
        case .tax: "Tax"
        case .reversal: "Reversal"
        case .payment: "Payment"
        case .emiConversion: "EMI conversion"
        case .refund: "Refund"
        }
    }
    var symbol: String {
        switch self {
        case .purchase: "bag"
        case .interest: "percent"
        case .fee: "square.stack.3d.up"
        case .tax: "doc.text"
        case .reversal: "arrow.uturn.backward"
        case .payment: "arrow.left.arrow.right"
        case .emiConversion: "arrow.triangle.2.circlepath"
        case .refund: "arrow.uturn.left.circle"
        }
    }
    /// Counts toward the charge audit.
    var isCharge: Bool { self == .interest || self == .fee || self == .tax || self == .reversal }
}

struct LedgerEntry: Identifiable, Hashable, Codable {
    var id: String
    var cardID: String
    var date: Date
    var title: String
    var amount: Money                 // always positive; direction comes from `kind`
    var kind: EntryKind
    var category: String
    var sourceID: String
    var provenance: Provenance
}

struct SourceDocument: Identifiable, Hashable, Codable {
    var id: String
    var title: String
    var statementDate: Date
    var note: String
    /// Identifies the file without keeping it, so another device can tell it was already imported.
    var contentSHA256: String? = nil
}

struct EMIPlan: Identifiable, Hashable, Codable {
    var id: String
    var cardID: String
    var name: String
    var remainingPrincipal: Money
    var annualRatePercent: Double
    var monthsRemaining: Int
    var closureQuote: Money?          // nil until the user enters the lender's quote
    var provenance: Provenance
}

struct Holding: Identifiable, Hashable, Codable {
    var id: String
    var name: String
    var assetClass: String
    var cost: Money
    var value: Money
    var valuationDate: Date
    var provenance: Provenance
}

struct Goal: Identifiable, Hashable, Codable {
    var id: String
    var title: String
    var target: Money
    var allocated: Money
    var targetDate: Date?
}

struct PlanAssumptions: Hashable, Codable {
    var monthlyNetSalary: Money
    var monthlyNonCardExpenses: Money
    var cashReserve: Money
    var oneTimeBonus: Money
    var includeBonus: Bool
    var months: Int
}

/// A dated record of balances. Demo snapshots are explicitly fictional; users create their own with "Save snapshot".
struct NetWorthSnapshot: Identifiable, Hashable, Codable {
    var id: String
    var date: Date
    var cash: Money
    var portfolio: Money
    var portfolioCost: Money
    var cardExposure: Money
    var provenance: Provenance
    var netWorth: Money { cash + portfolio - cardExposure }
}

struct FinanceData: Equatable, Codable {
    var asOf: Date
    var cash: Money
    var cards: [CardAccount]
    var entries: [LedgerEntry]
    var sources: [SourceDocument]
    var emiPlans: [EMIPlan]
    var holdings: [Holding]
    var goals: [Goal]
    var plan: PlanAssumptions
    var snapshots: [NetWorthSnapshot] = []
    var statements: [Statement] = []
    var bankAccounts: [BankAccount] = []
    var balances: [AccountBalance] = []
    var bankTransactions: [BankTransaction] = []      // synced only with a separate yes
    var imports: [ImportRecord] = []                  // this device only
    /// Where the current card and cash figures came from, by `BalanceOrigin` key. This device only.
    var origins: [String: BalanceOrigin] = [:]

    enum CodingKeys: String, CodingKey {
        case asOf, cash, cards, entries, sources, emiPlans, holdings, goals, plan, snapshots, statements
        case bankAccounts, balances, bankTransactions, imports, origins
    }

    static let empty = FinanceData(
        asOf: Date(), cash: .zero, cards: [], entries: [], sources: [], emiPlans: [], holdings: [], goals: [],
        plan: PlanAssumptions(monthlyNetSalary: .zero, monthlyNonCardExpenses: .zero, cashReserve: .zero,
                              oneTimeBonus: .zero, includeBonus: false, months: 3))
}

extension FinanceData {
    /// Tolerant decoding so state saved before `snapshots` existed still loads.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        asOf = try c.decode(Date.self, forKey: .asOf)
        cash = try c.decode(Money.self, forKey: .cash)
        cards = try c.decode([CardAccount].self, forKey: .cards)
        entries = try c.decode([LedgerEntry].self, forKey: .entries)
        sources = try c.decode([SourceDocument].self, forKey: .sources)
        emiPlans = try c.decode([EMIPlan].self, forKey: .emiPlans)
        holdings = try c.decode([Holding].self, forKey: .holdings)
        goals = try c.decode([Goal].self, forKey: .goals)
        plan = try c.decode(PlanAssumptions.self, forKey: .plan)
        snapshots = try c.decodeIfPresent([NetWorthSnapshot].self, forKey: .snapshots) ?? []
        statements = try c.decodeIfPresent([Statement].self, forKey: .statements) ?? []
        bankAccounts = try c.decodeIfPresent([BankAccount].self, forKey: .bankAccounts) ?? []
        balances = try c.decodeIfPresent([AccountBalance].self, forKey: .balances) ?? []
        bankTransactions = try c.decodeIfPresent([BankTransaction].self, forKey: .bankTransactions) ?? []
        imports = try c.decodeIfPresent([ImportRecord].self, forKey: .imports) ?? []
        origins = try c.decodeIfPresent([String: BalanceOrigin].self, forKey: .origins) ?? [:]
    }
}

enum AppearanceChoice: String, Codable, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

struct Preferences: Codable {
    var appearance: AppearanceChoice = .system
    var hideBalances = false
}
