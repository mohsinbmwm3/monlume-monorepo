import Foundation

/// Failures a screen needs to tell apart. Everything networking-related stays an `APIError`.
enum InsightsError: Error, Equatable {
    case api(APIError)
    case featureUnavailable(ServerCapability)     // the server says it doesn't offer this
    case syncNotEnabled                           // the account hasn't opted in; nothing was requested
    case mapping(InsightsMappingError)
    case unsupportedAccountState
}

/// Read-only access to server-derived insights. It never writes to local records.
protocol InsightsRepository {
    func health() async throws -> Bool
    func account() async throws -> AccountStatus
    func overview() async throws -> OverviewInsight
    func chargesAudit(cardID: String?, from: APIDate, to: APIDate) async throws -> ChargesAuditInsight
    func costOfCredit(cardID: String?, from: APIDate?, to: APIDate?, grouping: Reconciliation.Grouping) async throws -> CostOfCreditInsight
}

struct APIInsightsRepository: InsightsRepository {
    let client: APIClient

    func health() async throws -> Bool {
        try await call { try await client.send(Endpoints.health).status == "ok" }
    }

    func account() async throws -> AccountStatus {
        try await call { InsightsMapper.account(try await client.send(Endpoints.me)) }
    }

    func overview() async throws -> OverviewInsight {
        try await guarded(.overview) { try InsightsMapper.overview(try await client.send(Endpoints.overview)) }
    }

    func chargesAudit(cardID: String?, from: APIDate, to: APIDate) async throws -> ChargesAuditInsight {
        let endpoint = try await call { try Endpoints.chargesAudit(cardID: cardID, from: from, to: to) }
        return try await guarded(.auditCharges) { try InsightsMapper.chargesAudit(try await client.send(endpoint)) }
    }

    func costOfCredit(cardID: String?, from: APIDate?, to: APIDate?, grouping: Reconciliation.Grouping) async throws -> CostOfCreditInsight {
        let groupBy: Endpoints.Grouping
        switch grouping {
        case .month: groupBy = .month
        case .quarter: groupBy = .quarter
        case .year: groupBy = .year
        }
        let endpoint = try await call { try Endpoints.costOfCredit(cardID: cardID, from: from, to: to, groupBy: groupBy) }
        return try await guarded(.costOfCredit) { try InsightsMapper.costOfCredit(try await client.send(endpoint), grouping: grouping) }
    }

    // MARK: Error shaping

    /// Maps thrown errors to `InsightsError`. Cancellation is passed through as `.api(.cancelled)`.
    private func call<T>(_ body: () async throws -> T) async throws -> T {
        do { return try await body() }
        catch let e as InsightsError { throw e }
        catch let e as APIError { throw InsightsError.api(e) }
        catch let e as InsightsMappingError { throw InsightsError.mapping(e) }
        catch is CancellationError { throw InsightsError.api(.cancelled) }
    }

    /// Like `call`, and also turns a 403 SYNC_NOT_ENABLED / 501 into the states the UI handles gracefully.
    private func guarded<T>(_ capability: ServerCapability, _ body: () async throws -> T) async throws -> T {
        do { return try await call(body) }
        catch InsightsError.api(.forbidden(.syncNotEnabled)) { throw InsightsError.syncNotEnabled }
        catch InsightsError.api(.notImplemented) { throw InsightsError.featureUnavailable(capability) }
    }
}
