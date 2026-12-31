import Foundation

/// Per-account sync bookkeeping. It is stored inside `PersistedState`, so it is committed in the SAME encrypted, manifest-last
/// commit as the local records it describes: an outbox entry, the data change that caused it, the pull cursor and the mirror
/// of server versions can never disagree after a crash.
struct SyncMetadata: Codable, Equatable {
    struct Mirrored: Codable, Equatable {
        var version: Int
        var hash: String              // SHA-256 of the canonical wire bytes (snapshot timestamps excluded)
        var json: Data                // canonical wire bytes of the last known server payload
    }
    struct OutboxEntry: Codable, Equatable, Identifiable {
        var id: String                // mutationId (UUID), minted once and reused for every retry
        var key: String               // "kind/recordId"
        var operation: MutationOperation
        var baseVersion: Int
        var payload: Data?            // canonical wire bytes; nil for delete
        var hash: String?
        var createdAt: Date
        var attempts = 0
        var sentOnce = false          // true once a push may have reached the server (outcome unknown): never edit or re-id it
        var rejectedCode: String?     // server said invalid; never retried automatically
    }
    struct Conflict: Codable, Equatable, Identifiable {
        var id: String                // the mutationId that conflicted
        var key: String
        var code: String              // VERSION_CONFLICT | RECORD_DELETED | stale after wipe
        var operation: MutationOperation
        var mine: Data?               // local payload (nil when the local change was a delete)
        var serverVersion: Int?
        var server: Data?             // server payload (nil when deleted or unknown)
        var serverDeleted: Bool

        /// Source data (statements, documents, corrections) can't be edited on the server, so a live cloud copy always stands.
        var canKeepMine: Bool { serverDeleted || !(RecordMapper.split(key)?.0.isInsertOnly ?? true) }
    }

    var accountID: String?
    var enabled = false
    var consentVersion: Int?
    /// The user explicitly chose to upload the data already on this device. Nothing local is queued before this is true.
    var initialUploadApproved = false
    /// The user has answered "upload existing data or download only". Until then nothing is sent or applied.
    var initialChoiceMade = false
    /// What this server said it can store. Records and fields it doesn't list are kept on this device, because it would refuse them.
    var serverFeatures: [String]?
    /// Bank transactions need their own yes, on top of sync itself.
    var includesBankTransactions: Bool?
    /// Records from Gmail that are kept on this device.
    var heldFromGmail: Int?
    var epoch: Int?
    var cursor: String?
    var mirror: [String: Mirrored] = [:]
    var tombstones: [String] = []     // keys known deleted on the server; their ids are never reused
    var outbox: [OutboxEntry] = []
    var conflicts: [Conflict] = []
    var remoteOnly: [String: Data] = [:]
    var unsyncable: [String] = []     // local ids that can't be expressed on the wire

    var wireOptions: RecordMapper.Options {
        let f = Set(serverFeatures ?? [])
        return .init(bankTransactions: includesBankTransactions == true && f.contains("bankTransactions"), statementDetails: f.contains("statementDetails"))
    }
    var lastSyncAt: Date?
    var lastError: String?
    var wipePending = false
    /// Highest server revision seen. If the server ever reports less, its history was lost and nothing may be inferred from absence.
    var revision: Int?
    /// Consent was withdrawn on this device but the server hasn't confirmed it yet. Nothing syncs meanwhile.
    var withdrawalPending: Bool?

    /// Forgets everything learned from the server (a wipe, a reset, or consent withdrawal). Local records aren't touched, and nothing is
    /// uploaded again until the user decides again.
    mutating func forgetServerState() {
        initialUploadApproved = false; initialChoiceMade = false
        cursor = nil; revision = nil; epoch = nil
        mirror = [:]; tombstones = []; outbox = []; conflicts = []; remoteOnly = [:]; unsyncable = []
    }

    /// While downloading only, local edits aren't tracked against the cloud version they were made on. Before anything is uploaded the known
    /// versions are forgotten, so the server reports every difference as a conflict instead of accepting this device's older value.
    var isDownloadOnly: Bool { initialChoiceMade && !initialUploadApproved }

    var pendingCount: Int { outbox.filter { $0.rejectedCode == nil }.count }
    var rejected: [OutboxEntry] { outbox.filter { $0.rejectedCode != nil } }
}

enum SyncServiceError: Error, Equatable {
    case consentNotAcknowledged, demoData, vaultRequired, accountMismatch, notSaved, notEnabled, incompleteExport, exportLimitReached
    var userMessage: String {
        switch self {
        case .consentNotAcknowledged: return "Please confirm you understand how cloud sync stores your data."
        case .demoData: return "Demo data is never uploaded."
        case .vaultRequired: return "Set up the encrypted vault first. Cloud sync only runs on encrypted data."
        case .accountMismatch: return "You're signed in to a different account than the one this device syncs with. Nothing was changed."
        case .notSaved: return "MonLume couldn't save to this device. Try again."
        case .notEnabled: return "Cloud sync is off."
        case .incompleteExport: return "The export was incomplete, so it was discarded. Try again."
        case .exportLimitReached: return "You've reached the cloud export limit for today. Try again tomorrow."
        }
    }
}

enum SyncPhase: Equatable {
    case off                              // no account or consent
    case needsUploadDecision              // consent given; waiting for "upload existing data" or "download only"
    case idle
    case syncing(String)                  // human-readable step
    case blocked(SyncBlock)
    case failed(IntegrationFailure)

    enum SyncBlock: Equatable { case conflicts(Int), accountMismatch, wipePending, withdrawalPending, demoData, locked }
}

extension WireRecord {
    private struct Box: Decodable {
        let record: WireRecord
        init(from decoder: Decoder) throws {
            let raw = decoder.userInfo[CodingUserInfoKey(rawValue: "kind")!] as? RecordKind
            guard let kind = raw else { throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "no kind")) }
            record = try WireRecord.decode(kind: kind, from: try decoder.singleValueContainer())
        }
    }
    static func decode(kind: RecordKind, json: Data) throws -> WireRecord {
        let dec = JSONDecoder()
        dec.userInfo[CodingUserInfoKey(rawValue: "kind")!] = kind
        return try dec.decode(Box.self, from: json).record
    }
}
