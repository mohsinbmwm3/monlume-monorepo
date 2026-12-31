import Foundation

// Wire records for /v1/sync. Field-for-field with backend/src/sync/schemas.ts (strict objects). Optional means the schema
// allows the field to be absent; encoding omits nil, so decode-then-encode reproduces the canonical JSON.

enum RecordKind: String, Codable, CaseIterable {
    case bankAccount, balanceSnapshot, bankTransaction, creditCard, cardSnapshot, cardTransaction, sourceDocument, statement
    case correction, loan, investmentHolding, valuationSnapshot, goal, netWorthSnapshot, planAssumptions

    /// Push order: a record must never be pushed before the records it references (the server checks references).
    var pushTier: Int {
        switch self {
        case .bankAccount, .creditCard, .sourceDocument, .investmentHolding, .goal, .planAssumptions, .netWorthSnapshot: return 0
        case .balanceSnapshot, .bankTransaction, .cardSnapshot, .valuationSnapshot, .loan, .cardTransaction: return 1
        case .statement: return 2
        case .correction: return 3
        }
    }
    /// Source data is insert-only on the server: edits are rejected (IMMUTABLE_RECORD).
    var isInsertOnly: Bool { self == .statement || self == .correction || self == .sourceDocument }
}

struct BankAccountData: Codable, Equatable {
    var institutionName: String
    var displayName: String
    var lastFour: String?
    var currency: String?
    var accountType: String?          // savings | current | wallet | other
}
struct BalanceSnapshotData: Codable, Equatable {
    var accountId: String
    var balanceMinor: MinorString
    var currency: String?
    var balanceType: String           // ledger | available
    var asOf: APITimestamp
    var provenance: Provenance
    var sourceRef: String?
}
struct BankTransactionData: Codable, Equatable {
    var accountId: String
    var date: APIDate
    var title: String
    var amountMinor: MinorString
    var direction: LineDirection
    var category: String?
    var balanceAfterMinor: MinorString?
    var sourceId: String?
    var currency: String?
    var provenance: Provenance
}
struct CreditCardData: Codable, Equatable {
    var name: String
    var issuer: String?
    var maskedSuffix: String?
    var currency: String?
    var limitGroupId: String?
}
struct CardSnapshotData: Codable, Equatable {
    var cardId: String
    var currency: String?
    var creditLimitMinor: MinorString?
    var remainingBilledMinor: MinorString?
    var postedUnbilledMinor: MinorString?
    var futureEmiPrincipalMinor: MinorString?
    var pendingMinor: MinorString?
    var issuerStatedOutstandingMinor: MinorString?
    var statementDate: APIDate?
    var dueDate: APIDate?
    var asOf: APITimestamp
    var provenance: Provenance
    var sourceRef: String?
}
struct CardTransactionData: Codable, Equatable {
    var cardId: String
    var date: APIDate
    var title: String
    var amountMinor: MinorString
    var kind: EntryKind
    var category: String?
    var sourceId: String?
    var currency: String?
    var provenance: Provenance
    var status: String?               // pending | posted | billed (not modelled on iOS; preserved)
    var paidOn: APIDate?
    var linkedEntryId: String?
}
struct SourceDocumentData: Codable, Equatable {
    var title: String
    var statementDate: APIDate
    var note: String?
    var contentSha256: String?
    var pageCount: Int?
    var provider: String?
    var importedAt: APITimestamp?
}
struct StatementLineData: Codable, Equatable {
    var id: String
    var statementId: String
    var cardId: String
    var date: APIDate
    var title: String
    var amountMinor: MinorString
    var direction: LineDirection
    var category: StatementCategory
    var provenance: Provenance
    var sourceRef: String?
    var linkedLineId: String?
}
struct StatementData: Codable, Equatable {
    var cardId: String
    var currency: String?
    var periodStart: APIDate
    var periodEnd: APIDate
    var dueDate: APIDate?
    var openingMinor: MinorString
    var printedClosingMinor: MinorString
    var sourceId: String
    var provenance: Provenance
    var minimumDueMinor: MinorString?
    var creditLimitMinor: MinorString?
    var availableLimitMinor: MinorString?
    var lines: [StatementLineData]
}
struct CorrectionData: Codable, Equatable {
    var statementId: String
    var lineId: String
    var field: String                 // category | linkedLineId | excluded
    var value: String
    var reason: String
    var createdAt: APITimestamp
    var createdBy: String?
}
struct InstallmentData: Codable, Equatable {
    var dueDate: APIDate
    var principalMinor: MinorString
    var interestMinor: MinorString
    var status: String                // scheduled | paid | overdue
}
struct LoanData: Codable, Equatable {
    var name: String
    var lenderName: String?
    var cardId: String?
    var currency: String?
    var remainingPrincipalMinor: MinorString
    var annualRateBps: Int?
    var monthsRemaining: Int?
    var closureQuoteMinor: MinorString?
    var closureQuoteDate: APIDate?
    var status: String?               // active | closed | foreclosed
    var installments: [InstallmentData]?
    var asOf: APITimestamp?
    var provenance: Provenance
}
struct CashFlowData: Codable, Equatable {
    var date: APIDate
    var amountMinor: MinorString
}
struct InvestmentHoldingData: Codable, Equatable {
    var name: String
    var assetClass: String
    var currency: String?
    var costMinor: MinorString?
    var flows: [CashFlowData]?
    var flowsComplete: Bool?
    var provenance: Provenance
}
struct ValuationSnapshotData: Codable, Equatable {
    var holdingId: String
    var valueMinor: MinorString
    var currency: String?
    var asOf: APITimestamp
    var provenance: Provenance
    var sourceRef: String?
}
struct GoalData: Codable, Equatable {
    var title: String
    var currency: String?
    var targetMinor: MinorString
    var allocatedMinor: MinorString?
    var targetDate: APIDate?
}
struct NetWorthSnapshotData: Codable, Equatable {
    var date: APIDate
    var currency: String?
    var cashMinor: MinorString
    var portfolioMinor: MinorString
    var portfolioCostMinor: MinorString
    var cardExposureMinor: MinorString
    var provenance: Provenance
}
struct PlanAssumptionsData: Codable, Equatable {
    var currency: String?
    var monthlyNetSalaryMinor: MinorString
    var monthlyNonCardExpensesMinor: MinorString
    var cashReserveMinor: MinorString
    var oneTimeBonusMinor: MinorString
    var includeBonus: Bool
    var months: Int
}

/// One typed record payload. Decoding dispatches on the kind, so a payload can never be read as the wrong type.
enum WireRecord: Equatable {
    case bankAccount(BankAccountData), balanceSnapshot(BalanceSnapshotData), bankTransaction(BankTransactionData), creditCard(CreditCardData)
    case cardSnapshot(CardSnapshotData), cardTransaction(CardTransactionData), sourceDocument(SourceDocumentData)
    case statement(StatementData), correction(CorrectionData), loan(LoanData), investmentHolding(InvestmentHoldingData)
    case valuationSnapshot(ValuationSnapshotData), goal(GoalData), netWorthSnapshot(NetWorthSnapshotData), planAssumptions(PlanAssumptionsData)

    var kind: RecordKind {
        switch self {
        case .bankAccount: return .bankAccount
        case .balanceSnapshot: return .balanceSnapshot
        case .bankTransaction: return .bankTransaction
        case .creditCard: return .creditCard
        case .cardSnapshot: return .cardSnapshot
        case .cardTransaction: return .cardTransaction
        case .sourceDocument: return .sourceDocument
        case .statement: return .statement
        case .correction: return .correction
        case .loan: return .loan
        case .investmentHolding: return .investmentHolding
        case .valuationSnapshot: return .valuationSnapshot
        case .goal: return .goal
        case .netWorthSnapshot: return .netWorthSnapshot
        case .planAssumptions: return .planAssumptions
        }
    }

    static func decode(kind: RecordKind, from container: SingleValueDecodingContainer) throws -> WireRecord {
        switch kind {
        case .bankAccount: return .bankAccount(try container.decode(BankAccountData.self))
        case .balanceSnapshot: return .balanceSnapshot(try container.decode(BalanceSnapshotData.self))
        case .bankTransaction: return .bankTransaction(try container.decode(BankTransactionData.self))
        case .creditCard: return .creditCard(try container.decode(CreditCardData.self))
        case .cardSnapshot: return .cardSnapshot(try container.decode(CardSnapshotData.self))
        case .cardTransaction: return .cardTransaction(try container.decode(CardTransactionData.self))
        case .sourceDocument: return .sourceDocument(try container.decode(SourceDocumentData.self))
        case .statement: return .statement(try container.decode(StatementData.self))
        case .correction: return .correction(try container.decode(CorrectionData.self))
        case .loan: return .loan(try container.decode(LoanData.self))
        case .investmentHolding: return .investmentHolding(try container.decode(InvestmentHoldingData.self))
        case .valuationSnapshot: return .valuationSnapshot(try container.decode(ValuationSnapshotData.self))
        case .goal: return .goal(try container.decode(GoalData.self))
        case .netWorthSnapshot: return .netWorthSnapshot(try container.decode(NetWorthSnapshotData.self))
        case .planAssumptions: return .planAssumptions(try container.decode(PlanAssumptionsData.self))
        }
    }

    func encode(to container: inout SingleValueEncodingContainer) throws {
        switch self {
        case .bankAccount(let d): try container.encode(d)
        case .balanceSnapshot(let d): try container.encode(d)
        case .bankTransaction(let d): try container.encode(d)
        case .creditCard(let d): try container.encode(d)
        case .cardSnapshot(let d): try container.encode(d)
        case .cardTransaction(let d): try container.encode(d)
        case .sourceDocument(let d): try container.encode(d)
        case .statement(let d): try container.encode(d)
        case .correction(let d): try container.encode(d)
        case .loan(let d): try container.encode(d)
        case .investmentHolding(let d): try container.encode(d)
        case .valuationSnapshot(let d): try container.encode(d)
        case .goal(let d): try container.encode(d)
        case .netWorthSnapshot(let d): try container.encode(d)
        case .planAssumptions(let d): try container.encode(d)
        }
    }
}

/// Codable wrapper so a `WireRecord` can sit in a keyed container next to its `kind`.
struct WireRecordPayload: Encodable {
    let record: WireRecord
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try record.encode(to: &c)
    }
}

// MARK: Push

enum MutationOperation: String, Codable { case upsert, delete }

struct PushMutationDTO: Encodable {
    var mutationId: String             // UUID
    var kind: RecordKind
    var recordId: String
    var baseVersion: Int
    var operation: MutationOperation
    var data: WireRecord?              // required for upsert, forbidden for delete

    enum CodingKeys: String, CodingKey { case mutationId, kind, recordId, baseVersion, operation, data }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(mutationId, forKey: .mutationId); try c.encode(kind, forKey: .kind)
        try c.encode(recordId, forKey: .recordId); try c.encode(baseVersion, forKey: .baseVersion)
        try c.encode(operation, forKey: .operation)
        if let data { try c.encode(WireRecordPayload(record: data), forKey: .data) }
    }
}

struct PushRequestDTO: Encodable {
    var schemaVersion = 1
    var mutations: [PushMutationDTO]
}

struct ServerRecordDTO: Decodable, Equatable {
    var kind: RecordKind
    var recordId: String
    var version: Int
    var deleted: Bool
    var data: WireRecord?
    var revision: Int
    var updatedAt: APITimestamp

    enum CodingKeys: String, CodingKey { case kind, recordId, version, deleted, data, revision, updatedAt }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(RecordKind.self, forKey: .kind)
        recordId = try c.decode(String.self, forKey: .recordId)
        version = try c.decode(Int.self, forKey: .version)
        deleted = try c.decode(Bool.self, forKey: .deleted)
        revision = try c.decode(Int.self, forKey: .revision)
        updatedAt = try c.decode(APITimestamp.self, forKey: .updatedAt)
        data = try Self.optionalPayload(kind: kind, in: c, key: .data)
    }
    static func optionalPayload<K: CodingKey>(kind: RecordKind, in c: KeyedDecodingContainer<K>, key: K) throws -> WireRecord? {
        guard c.contains(key), try !c.decodeNil(forKey: key) else { return nil }
        let nested = try c.superDecoder(forKey: key)
        return try WireRecord.decode(kind: kind, from: try nested.singleValueContainer())
    }
}

struct MutationResultDTO: Decodable, Equatable {
    struct Failure: Decodable, Equatable {
        struct Issue: Decodable, Equatable { var path: String; var code: String }
        var code: String
        var issues: [Issue]?
    }
    enum Status: String, Decodable { case accepted, duplicate, conflict, invalid }
    var mutationId: String?
    var status: Status
    var kind: RecordKind?
    var recordId: String?
    var version: Int?
    var revision: Int?
    var error: Failure?
    var serverRecord: ServerRecordDTO?
}

struct PushResponseDTO: Decodable, Equatable, SchemaVersioned {
    var schemaVersion: Int
    var results: [MutationResultDTO]
    var highWaterRevision: Int
    var epoch: Int
}

// MARK: Pull and snapshot

struct ChangeDTO: Decodable, Equatable {
    var revision: Int
    var kind: RecordKind
    var recordId: String
    var version: Int
    var operation: MutationOperation
    var data: WireRecord?
    var updatedAt: APITimestamp
    var schemaVersion: Int

    enum CodingKeys: String, CodingKey { case revision, kind, recordId, version, operation, data, updatedAt, schemaVersion }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        revision = try c.decode(Int.self, forKey: .revision); kind = try c.decode(RecordKind.self, forKey: .kind)
        recordId = try c.decode(String.self, forKey: .recordId); version = try c.decode(Int.self, forKey: .version)
        operation = try c.decode(MutationOperation.self, forKey: .operation)
        updatedAt = try c.decode(APITimestamp.self, forKey: .updatedAt); schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        data = try ServerRecordDTO.optionalPayload(kind: kind, in: c, key: .data)
    }
}

struct PullResponseDTO: Decodable, Equatable {
    var changes: [ChangeDTO]
    var nextCursor: String
    var hasMore: Bool
    var highWaterRevision: Int
    var epoch: Int
}

struct SnapshotRecordDTO: Decodable, Equatable {
    var kind: RecordKind
    var recordId: String
    var version: Int
    var schemaVersion: Int
    var data: WireRecord
    var updatedAt: String

    enum CodingKeys: String, CodingKey { case kind, recordId, version, schemaVersion, data, updatedAt }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(RecordKind.self, forKey: .kind); recordId = try c.decode(String.self, forKey: .recordId)
        version = try c.decode(Int.self, forKey: .version); schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        updatedAt = try c.decode(String.self, forKey: .updatedAt)
        guard let d = try ServerRecordDTO.optionalPayload(kind: kind, in: c, key: .data) else {
            throw DecodingError.dataCorruptedError(forKey: .data, in: c, debugDescription: "snapshot record without data")
        }
        data = d
    }
}

struct SnapshotPageDTO: Decodable, Equatable {
    var epoch: Int
    var snapshotRevision: Int
    var records: [SnapshotRecordDTO]
    var nextCursor: String?
    var hasMore: Bool
    var resumeCursor: String?
}

// MARK: Consent, wipe, deletion

struct ConsentRequestDTO: Encodable {
    var state: String                  // enabled | disabled
    var consentVersion: Int
}
struct ConsentResponseDTO: Decodable, Equatable { var sync: MeDTO.Sync }
struct WipeResponseDTO: Decodable, Equatable { var status: String; var syncDisabled: Bool; var message: String? }
struct DeleteAccountResponseDTO: Decodable, Equatable { var status: String; var accessFrozen: Bool; var message: String? }

// MARK: Export

struct ExportJobDTO: Decodable, Equatable, SchemaVersioned {
    var exportId: String
    var createdAt: APITimestamp
    var expiresAt: APITimestamp
    var revisionAtCreation: Int
    var recordCount: Int
    var schemaVersion: Int
    var status: String
}

struct ExportManifestDTO: Codable, Equatable {
    struct Account: Codable, Equatable { var userId: String; var createdAt: APITimestamp; var status: String }
    struct Sync: Codable, Equatable { var state: String; var consentVersion: Int?; var consentUpdatedAt: APITimestamp? }
    var exportId: String
    var createdAt: APITimestamp
    var expiresAt: APITimestamp
    var schemaVersion: Int
    var revisionAtCreation: Int
    var recordCount: Int
    var currentRevision: Int
    var consistency: String            // "live": pages read current state, not a point-in-time copy
    var account: Account
    var sync: Sync
}

struct ExportRecordDTO: Codable, Equatable {
    var kind: RecordKind
    var recordId: String
    var version: Int
    var schemaVersion: Int
    var data: WireRecord
    var createdAt: APITimestamp
    var updatedAt: APITimestamp

    enum CodingKeys: String, CodingKey { case kind, recordId, version, schemaVersion, data, createdAt, updatedAt }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(RecordKind.self, forKey: .kind); recordId = try c.decode(String.self, forKey: .recordId)
        version = try c.decode(Int.self, forKey: .version); schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        createdAt = try c.decode(APITimestamp.self, forKey: .createdAt); updatedAt = try c.decode(APITimestamp.self, forKey: .updatedAt)
        guard let d = try ServerRecordDTO.optionalPayload(kind: kind, in: c, key: .data) else {
            throw DecodingError.dataCorruptedError(forKey: .data, in: c, debugDescription: "export record without data")
        }
        data = d
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind, forKey: .kind); try c.encode(recordId, forKey: .recordId)
        try c.encode(version, forKey: .version); try c.encode(schemaVersion, forKey: .schemaVersion)
        try c.encode(WireRecordPayload(record: data), forKey: .data)
        try c.encode(createdAt, forKey: .createdAt); try c.encode(updatedAt, forKey: .updatedAt)
    }
}

struct ExportPageDTO: Decodable, Equatable {
    var manifest: ExportManifestDTO
    var records: [ExportRecordDTO]
    var nextCursor: String?
    var hasMore: Bool
}
