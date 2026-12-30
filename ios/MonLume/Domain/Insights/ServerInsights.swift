import Foundation

// Read-only views of what the backend derived from synced records. They are separate from `FinanceData`: server data
// never replaces local records. Unknown values are `nil`, never zero, and completeness flags travel with the numbers.

struct CoverageWarning: Equatable, Hashable, Identifiable {
    var code: String
    var recordIDs: [String]
    var id: String { code + "|" + recordIDs.joined(separator: ",") }
}

enum SyncState: Equatable {
    case notEnrolled, enabled, disabled
    case unknown(String)
}

enum AccountLifecycle: Equatable {
    case active, deletionPending, deleted
    case unknown(String)
}

/// Features the server reports under `capabilities`. A missing key means unsupported.
enum ServerCapability: String, CaseIterable {
    case sync, overview, auditCharges, reconciliation, costOfCredit, planPreview
}

struct AccountStatus: Equatable {
    var userID: String
    var lifecycle: AccountLifecycle
    var syncState: SyncState
    var consentVersion: Int?
    var requiredConsentVersion: Int?
    var syncEpoch: Int
    var wipePending: Bool
    var capabilities: [String: Bool]
    var supportedSchemaVersions: [Int]

    func supports(_ c: ServerCapability) -> Bool { capabilities[c.rawValue] ?? false }
    var syncEnabled: Bool { syncState == .enabled }
}

enum IssuerReconciliation: Equatable {
    case matches, differs, unavailable
    case unknown(String)
}

struct OverviewInsight: Equatable {
    struct Account: Equatable, Identifiable {
        var id: String { accountID }
        var accountID: String
        var balance: Money?
        var balanceType: String?
        var asOf: Date?
        var provenance: Provenance
        var snapshotID: String?
    }
    struct Cash: Equatable { var total: Money; var isComplete: Bool; var accounts: [Account] }

    struct CardExposure: Equatable, Identifiable {
        var id: String { cardID }
        var cardID: String
        var exposure: Money?                 // nil: unknown, because a component is missing
        var knownPart: Money
        var isComplete: Bool
        var missingComponents: [String]
        var pending: Money?
        var creditLimit: Money?
        var issuerStatedOutstanding: Money?
        var issuerMinusEstimate: Money?
        var issuerReconciliation: IssuerReconciliation
        var estimatedUtilizationBps: Int?
        var issuerUtilizationBps: Int?
    }
    struct LimitGroup: Equatable, Identifiable {
        var id: String { groupID }
        var groupID: String
        var cardIDs: [String]
        var creditLimit: Money?
        var exposure: Money?
        var isComplete: Bool
        var mixedCurrency: Bool
        var estimatedUtilizationBps: Int?
    }
    struct Cards: Equatable { var knownExposure: Money; var isComplete: Bool; var items: [CardExposure]; var limitGroups: [LimitGroup] }

    struct Holding: Equatable, Identifiable {
        var id: String { holdingID }
        var holdingID: String
        var value: Money?
        var asOf: Date?
        var absoluteReturnBps: Int?
        var xirrBps: Int?
        var xirrNote: String?
    }
    struct Investments: Equatable { var totalValue: Money; var isComplete: Bool; var holdings: [Holding] }

    struct NetWorth: Equatable {
        var assets: Money
        var liabilities: Money
        var netWorth: Money
        /// False when some inputs are unknown, so the figure is a total of known items only.
        var isTrueTotal: Bool
    }

    var generatedAt: Date
    var currency: String
    var isComplete: Bool
    var warnings: [CoverageWarning]
    var cash: Cash
    var cards: Cards
    var nonCardLoansOutstanding: Money
    var cardLinkedLoanCount: Int
    var nonCardLoanCount: Int
    var investments: Investments
    var netWorth: NetWorth
}

struct ChargesAuditInsight: Equatable {
    var cardID: String?
    var from: Date
    var to: Date
    var currency: String
    var charges: Calculators.AuditSummary          // interest, fees, taxes and verified reversals
    var grossCharges: Money
    var netCharges: Money
    var confirmedPaid: Money
    var billedNotConfirmedPaid: Money
    var chargeRecordIDs: [String]
    var reversalRecordIDs: [String]
    var unverifiedReversalRecordIDs: [String]
    var warnings: [CoverageWarning]
}

struct CostOfCreditInsight: Equatable {
    var currency: String
    /// Currencies the server left out of every total (no conversion is ever done).
    var excludedCurrencies: [String]
    var charges: Calculators.AuditSummary
    var confirmedPayments: Money
    var outstanding: Money
    var futureEMIPrincipal: Money
    /// False when at least one card's future EMI principal is unknown; the figure is then a known-cards total.
    var futureEMIPrincipalIsComplete: Bool
    var cardsWithKnownEMIPrincipal: Int
    var cardsWithUnknownEMIPrincipal: Int
    var purchases: Money
    var byCard: [Reconciliation.CardCost]
    var byCategory: [Reconciliation.CategoryCost]
    /// Category codes this app version doesn't know. Their amounts are still included in the totals above.
    var unrecognisedCategories: [String]
    var byBucket: [Reconciliation.BucketCost]
    var duplicatesExcluded: Int
    var statementCount: Int
    var needsReviewCount: Int
    var missingStatementCount: Int
    var estimatedLineCount: Int
}
