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
    }

    var accountID: String?
    var enabled = false
    var consentVersion: Int?
    /// The user explicitly chose to upload the data already on this device. Nothing local is queued before this is true.
    var initialUploadApproved = false
    /// The user has answered "upload existing data or download only". Until then nothing is sent or applied.
    var initialChoiceMade = false
    var epoch: Int?
    var cursor: String?
    var mirror: [String: Mirrored] = [:]
    var tombstones: [String] = []     // keys known deleted on the server; their ids are never reused
    var outbox: [OutboxEntry] = []
    var conflicts: [Conflict] = []
    var remoteOnly: [String: Data] = [:]
    var unsyncable: [String] = []     // local ids that can't be expressed on the wire
    var lastSyncAt: Date?
    var lastError: String?
    var wipePending = false

    var pendingCount: Int { outbox.filter { $0.rejectedCode == nil }.count }
    var rejected: [OutboxEntry] { outbox.filter { $0.rejectedCode != nil } }
}

enum SyncPhase: Equatable {
    case off                              // no account or consent
    case needsUploadDecision              // consent given; waiting for "upload existing data" or "download only"
    case idle
    case syncing(String)                  // human-readable step
    case blocked(SyncBlock)
    case failed(IntegrationFailure)

    enum SyncBlock: Equatable { case conflicts(Int), accountMismatch, wipePending, demoData, locked }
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
