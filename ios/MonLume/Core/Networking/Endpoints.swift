import Foundation

/// Typed definitions of the endpoints this milestone supports. All are GET and read-only.
enum Endpoints {
    private static func versioned<R: SchemaVersioned>(_ r: R) throws { try SupportedSchema.check(r.schemaVersion) }

    /// Public liveness probe. No credentials.
    static var health: Endpoint<HealthDTO> {
        Endpoint(method: .get, path: "/health", requiresAuthentication: false, timeout: 5)
    }

    static var me: Endpoint<MeDTO> {
        Endpoint(method: .get, path: "/v1/me", validate: { try versioned($0) })
    }

    /// Needs cloud sync to be enabled for the account (403 SYNC_NOT_ENABLED otherwise).
    static var overview: Endpoint<OverviewDTO> {
        Endpoint(method: .get, path: "/v1/overview", validate: { try versioned($0) })
    }

    /// `from` and `to` are mandatory (inclusive). `currency` is optional and, when omitted, the server's default applies.
    static func chargesAudit(cardID: String? = nil, from: APIDate, to: APIDate, currency: String? = nil) throws -> Endpoint<ChargesAuditDTO> {
        guard from <= to else { throw APIError.validation([APIError.Issue(path: "to", code: "before_from")]) }
        var query = [URLQueryItem(name: "from", value: from.string), URLQueryItem(name: "to", value: to.string)]
        if let cardID {
            guard OpaqueID.isValid(cardID) else { throw APIError.validation([APIError.Issue(path: "cardId", code: "invalid_id")]) }
            query.append(URLQueryItem(name: "cardId", value: cardID))
        }
        if let currency {
            guard ["INR", "USD", "EUR", "GBP"].contains(currency) else { throw APIError.validation([APIError.Issue(path: "currency", code: "invalid_value")]) }
            query.append(URLQueryItem(name: "currency", value: currency))
        }
        return Endpoint(method: .get, path: "/v1/audit/charges", query: query, validate: { try versioned($0) })
    }

    enum Grouping: String, CaseIterable { case month, quarter, year }

    /// `from` and `to` are optional statement period-end bounds; omit both for lifetime.
    static func costOfCredit(cardID: String? = nil, from: APIDate? = nil, to: APIDate? = nil, groupBy: Grouping = .month) throws -> Endpoint<CostOfCreditDTO> {
        if let from, let to, from > to { throw APIError.validation([APIError.Issue(path: "to", code: "before_from")]) }
        var query: [URLQueryItem] = []
        if let cardID {
            guard OpaqueID.isValid(cardID) else { throw APIError.validation([APIError.Issue(path: "cardId", code: "invalid_id")]) }
            query.append(URLQueryItem(name: "cardId", value: cardID))
        }
        if let from { query.append(URLQueryItem(name: "from", value: from.string)) }
        if let to { query.append(URLQueryItem(name: "to", value: to.string)) }
        query.append(URLQueryItem(name: "groupBy", value: groupBy.rawValue))
        return Endpoint(method: .get, path: "/v1/cost-of-credit", query: query, validate: { try versioned($0) })
    }
}
