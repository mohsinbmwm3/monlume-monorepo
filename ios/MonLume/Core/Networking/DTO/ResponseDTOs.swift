import Foundation

// Wire models for the read-only endpoints. They mirror backend/docs/openapi.yaml exactly and carry no behaviour.
// Money is `MinorString`, ratios are `BpsValue`, times are `APITimestamp`. Fields the schema allows to be null or absent
// are optionals: absent means unknown, never zero. Mapping to domain types lives in Data/Remote.

/// Implemented by responses that carry a schema version, so the client can refuse versions it doesn't understand.
protocol SchemaVersioned { var schemaVersion: Int { get } }

enum SupportedSchema {
    static let versions: Set<Int> = [1]
    static func check(_ v: Int) throws {
        guard versions.contains(v) else { throw APIError.unsupportedSchema(v) }
    }
}

struct HealthDTO: Codable, Equatable {
    var status: String
}

// MARK: /v1/me

struct MeDTO: Codable, Equatable, SchemaVersioned {
    struct User: Codable, Equatable {
        var userId: String
        var status: String                  // active | deletion_pending | deleted
        var createdAt: APITimestamp
    }
    struct Sync: Codable, Equatable {
        var state: String                   // not_enrolled | enabled | disabled
        var consentVersion: Int?
        var consentUpdatedAt: APITimestamp?
        var epoch: Int
        var wipePending: Bool
        var requiredConsentVersion: Int?
    }
    struct Limits: Codable, Equatable {
        var maxMutationsPerBatch: Int
        var maxRequestBytes: Int
        var maxPageSize: Int
        var maxRecords: Int
    }
    var user: User
    var sync: Sync
    var capabilities: [String: Bool]
    var schemaVersion: Int
    var supportedSchemaVersions: [Int]
    var limits: Limits
}

// MARK: Shared

struct WarningDTO: Codable, Equatable {
    var code: String
    var message: String?                    // never shown to people; the code is mapped instead
    var recordIds: [String]?
}

// MARK: /v1/overview

struct OverviewDTO: Codable, Equatable, SchemaVersioned {
    struct Coverage: Codable, Equatable {
        var complete: Bool
        var warnings: [WarningDTO]
    }
    struct Cash: Codable, Equatable {
        struct Account: Codable, Equatable {
            var accountId: String
            var balanceMinor: MinorString?
            var balanceType: String?
            var asOf: APITimestamp?
            var snapshotId: String?
            var provenance: String?
        }
        var totalMinor: MinorString
        var complete: Bool
        var sources: [String]
        var accounts: [Account]
    }
    struct Cards: Codable, Equatable {
        struct Item: Codable, Equatable {
            var cardId: String
            var snapshotId: String?
            var exposureMinor: MinorString?
            var knownPartMinor: MinorString
            var complete: Bool
            var missingComponents: [String]
            var pendingMinor: MinorString?
            var creditLimitMinor: MinorString?
            var issuerStatedOutstandingMinor: MinorString?
            var issuerMinusEstimateMinor: MinorString?
            var issuerReconciliation: String        // matches | differs | unavailable
            var estimatedUtilizationBps: BpsValue?
            var issuerUtilizationBps: BpsValue?
        }
        struct LimitGroup: Codable, Equatable {
            var groupId: String
            var cardIds: [String]
            var creditLimitMinor: MinorString?
            var exposureMinor: MinorString?
            var complete: Bool
            var mixedCurrency: Bool
            var estimatedUtilizationBps: BpsValue?
        }
        var knownExposureMinor: MinorString
        var complete: Bool
        var items: [Item]
        var limitGroups: [LimitGroup]
    }
    struct Loans: Codable, Equatable {
        var nonCardOutstandingMinor: MinorString
        var cardLinkedCount: Int
        var nonCardCount: Int
    }
    struct Investments: Codable, Equatable {
        struct Item: Codable, Equatable {
            var holdingId: String
            var valueMinor: MinorString?
            var asOf: APITimestamp?
            var valuationId: String?
            var absoluteReturnBps: BpsValue?
            var xirrBps: BpsValue?
            var xirrNote: String?
        }
        var totalValueMinor: MinorString
        var complete: Bool
        var items: [Item]
    }
    struct NetWorth: Codable, Equatable {
        var assetsMinor: MinorString
        var liabilitiesMinor: MinorString
        var netWorthMinor: MinorString
        var isTrueTotal: Bool
    }
    var schemaVersion: Int
    var generatedAt: APITimestamp
    var reportingCurrency: String
    var coverage: Coverage
    var cash: Cash
    var cards: Cards
    var loans: Loans
    var investments: Investments
    var netWorth: NetWorth
}

// MARK: /v1/audit/charges

struct ChargesAuditDTO: Codable, Equatable, SchemaVersioned {
    struct References: Codable, Equatable {
        var charges: [String]
        var reversals: [String]
        var unverifiedReversals: [String]
    }
    var schemaVersion: Int
    var cardId: String?
    var from: APIDate
    var to: APIDate
    var currency: String
    var interestMinor: MinorString
    var feesMinor: MinorString
    var taxesMinor: MinorString
    var grossChargesMinor: MinorString
    var verifiedReversalsMinor: MinorString
    var netChargesMinor: MinorString
    var confirmedPaidMinor: MinorString
    var billedNotConfirmedPaidMinor: MinorString
    var references: References
    var warnings: [WarningDTO]
}

// MARK: /v1/cost-of-credit

struct CostOfCreditDTO: Codable, Equatable, SchemaVersioned {
    struct Charges: Codable, Equatable {
        var interestMinor: MinorString
        var feesMinor: MinorString
        var taxesMinor: MinorString
        var reversalsMinor: MinorString
        var netMinor: MinorString
    }
    struct CardCharges: Codable, Equatable {
        var cardId: String
        var interestMinor: MinorString
        var feesMinor: MinorString
        var taxesMinor: MinorString
        var reversalsMinor: MinorString
        var netMinor: MinorString
    }
    struct BucketCharges: Codable, Equatable {
        var start: APIDate
        var interestMinor: MinorString
        var feesMinor: MinorString
        var taxesMinor: MinorString
        var reversalsMinor: MinorString
        var netMinor: MinorString
    }
    struct Category: Codable, Equatable {
        var category: String
        var amountMinor: MinorString
        var count: Int
    }
    struct EMICompleteness: Codable, Equatable {
        var knownCards: Int
        var unknownCards: Int
    }
    var schemaVersion: Int
    var currency: String
    var excludedCurrencies: [String]
    var charges: Charges
    var confirmedPaymentsMinor: MinorString
    var outstandingMinor: MinorString
    var futureEmiPrincipalMinor: MinorString
    var futureEmiPrincipalComplete: Bool
    var futureEmiPrincipalCompleteness: EMICompleteness
    var purchasesMinor: MinorString
    var byCard: [CardCharges]
    var byCategory: [Category]
    var byBucket: [BucketCharges]
    var duplicatesExcluded: Int
    var statementCount: Int
    var needsReviewCount: Int
    var missingStatementCount: Int
    var estimatedLineCount: Int
}

// MARK: /v1/reconciliation

struct ReconciliationDTO: Codable, Equatable, SchemaVersioned {
    struct Totals: Codable, Equatable {
        var purchasesMinor: MinorString
        var paymentsMinor: MinorString
        var refundsMinor: MinorString
        var interestMinor: MinorString
        var feesMinor: MinorString
        var taxesMinor: MinorString
        var reversalsMinor: MinorString
        var emiConversionsMinor: MinorString
        var emiInstalmentsMinor: MinorString
        var adjustmentsDebitMinor: MinorString
        var adjustmentsCreditMinor: MinorString
    }
    struct Result: Codable, Equatable {
        var statementId: String
        var cardId: String
        var status: String                      // reconciled | mismatch | missingStatement | continuityBreak | estimated
        var computedClosingMinor: MinorString
        var printedClosingMinor: MinorString
        var differenceMinor: MinorString
        var openingDifferenceMinor: MinorString?
        var missingMonthsBefore: Int
        var gapDifferenceMinor: MinorString?
        var estimatedLineCount: Int
        var issues: [String]                    // never shown to people; the app words its own
        var totals: Totals
    }
    var schemaVersion: Int
    var results: [Result]
}
