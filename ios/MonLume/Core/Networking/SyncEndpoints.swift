import Foundation

/// Typed definitions for the sync, consent and account-lifecycle routes.
extension Endpoints {
    /// Limits from the contract (`/v1/me` reports the same numbers). The client enforces them before sending.
    enum SyncLimits {
        static let maxMutationsPerBatch = 25
        static let maxRequestBytes = 128 * 1024
        static let maxPageSize = 100
    }

    private static func json<T: Encodable>(_ v: T) throws -> Data {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]
        return try e.encode(v)
    }
    private static func page(_ cursor: String?, _ limit: Int) -> [URLQueryItem] {
        var q = [URLQueryItem(name: "limit", value: String(min(max(limit, 1), SyncLimits.maxPageSize)))]
        if let cursor, !cursor.isEmpty { q.append(URLQueryItem(name: "cursor", value: cursor)) }
        return q
    }

    /// Pushing is safe to retry automatically: every mutation carries a durable `mutationId` and the server de-duplicates.
    static func push(_ mutations: [PushMutationDTO]) throws -> Endpoint<PushResponseDTO> {
        guard !mutations.isEmpty, mutations.count <= SyncLimits.maxMutationsPerBatch else { throw APIError.invalidRequest("batch size") }
        let body = try json(PushRequestDTO(mutations: mutations))
        guard body.count <= SyncLimits.maxRequestBytes else { throw APIError.invalidRequest("payload size") }
        return Endpoint(method: .post, path: "/v1/sync/push", body: body, isIdempotent: true, validate: { try SupportedSchema.check($0.schemaVersion) })
    }
    static func pull(cursor: String?, limit: Int = 100) -> Endpoint<PullResponseDTO> {
        Endpoint(method: .get, path: "/v1/sync/pull", query: page(cursor, limit))
    }
    static func snapshot(cursor: String?, limit: Int = 100) -> Endpoint<SnapshotPageDTO> {
        Endpoint(method: .get, path: "/v1/sync/snapshot", query: page(cursor, limit))
    }
    static func consent(enabled: Bool, version: Int) throws -> Endpoint<ConsentResponseDTO> {
        Endpoint(method: .put, path: "/v1/sync/consent", body: try json(ConsentRequestDTO(state: enabled ? "enabled" : "disabled", consentVersion: version)), isIdempotent: true)
    }
    /// Removes cloud copies. Needs a recent sign-in; the local data is untouched.
    static var wipeCloudData: Endpoint<WipeResponseDTO> { Endpoint(method: .delete, path: "/v1/sync/data", isIdempotent: false, successStatuses: [202]) }
    /// Needs a fresh sign-in with the account-delete scope.
    static var deleteAccount: Endpoint<DeleteAccountResponseDTO> { Endpoint(method: .delete, path: "/v1/account", isIdempotent: false, successStatuses: [202]) }

    /// Creates an export manifest. Needs a recent sign-in with the export scope; the server allows a few per day.
    static var createExport: Endpoint<ExportJobDTO> {
        Endpoint(method: .post, path: "/v1/account/export", isIdempotent: false, successStatuses: [201], validate: { try SupportedSchema.check($0.schemaVersion) })
    }
    static func exportPage(id: String, cursor: String?, limit: Int = 100) throws -> Endpoint<ExportPageDTO> {
        guard OpaqueID.isValid(id) else { throw APIError.invalidRequest("export id") }
        return Endpoint(method: .get, path: "/v1/account/export/\(id)", query: page(cursor, limit), validate: { try SupportedSchema.check($0.manifest.schemaVersion) })
    }

    /// `from` and `to` are optional inclusive statement period-end bounds.
    static func reconciliation(cardID: String? = nil, from: APIDate? = nil, to: APIDate? = nil) throws -> Endpoint<ReconciliationDTO> {
        if let from, let to, from > to { throw APIError.validation([APIError.Issue(path: "to", code: "before_from")]) }
        var query: [URLQueryItem] = []
        if let cardID {
            guard OpaqueID.isValid(cardID) else { throw APIError.validation([APIError.Issue(path: "cardId", code: "invalid_id")]) }
            query.append(URLQueryItem(name: "cardId", value: cardID))
        }
        if let from { query.append(URLQueryItem(name: "from", value: from.string)) }
        if let to { query.append(URLQueryItem(name: "to", value: to.string)) }
        return Endpoint(method: .get, path: "/v1/reconciliation", query: query, validate: { try SupportedSchema.check($0.schemaVersion) })
    }
}
