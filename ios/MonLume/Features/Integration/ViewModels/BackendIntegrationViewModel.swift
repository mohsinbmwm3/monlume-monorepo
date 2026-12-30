import Foundation
import Observation

/// What a screen shows for one server-derived section.
enum LoadState<Value: Equatable>: Equatable {
    case idle
    case loading
    case loaded(Value)
    case failed(IntegrationFailure)

    var value: Value? { if case .loaded(let v) = self { return v } else { return nil } }
}

/// Failures reduced to the handful of cases a person can act on. Never carries server text.
enum IntegrationFailure: Equatable {
    case offline, timedOut, notSignedIn, syncNotEnabled
    case unsupported(String)         // the server or this app version doesn't offer it
    case invalidRequest, unreadableResponse, serverProblem
    case signInAgain, accountUnavailable, rateLimited, wipeInProgress, notSaved

    var message: String {
        switch self {
        case .offline: return "You're offline. MonLume still works with the data on this device."
        case .timedOut: return "The server took too long to answer. Try again."
        case .notSignedIn: return "Sign in to see this."
        case .syncNotEnabled: return "Cloud sync is off for this account, so there is nothing to show yet."
        case .unsupported(let what): return "\(what) isn't available yet."
        case .invalidRequest: return "That request wasn't valid."
        case .unreadableResponse: return "The server's answer couldn't be read. The app may need an update."
        case .serverProblem: return "The server had a problem. Try again later."
        case .signInAgain: return "Sign in again to continue."
        case .accountUnavailable: return "This account can't be used right now. Your data on this device is unchanged."
        case .rateLimited: return "Too many requests. Wait a moment and try again."
        case .wipeInProgress: return "Your cloud copy is still being deleted. Try again shortly."
        case .notSaved: return "MonLume couldn't save to this device, so sync stopped. Free up space or unlock the device, then try again."
        }
    }

    /// nil means "not a failure to show": the work was cancelled.
    static func from(_ error: Error) -> IntegrationFailure? {
        if error is CancellationError { return nil }
        if let e = error as? InsightsError {
            switch e {
            case .syncNotEnabled: return .syncNotEnabled
            case .featureUnavailable(let c): return .unsupported(c.rawValue)
            case .mapping: return .unreadableResponse
            case .unsupportedAccountState: return .serverProblem
            case .api(let api): return from(api)
            }
        }
        if let api = error as? APIError { return from(api) }
        if error as? SyncServiceError == .notSaved { return .notSaved }
        return .serverProblem
    }

    private static func from(_ api: APIError) -> IntegrationFailure? {
        switch api {
        case .cancelled: return nil
        case .offline: return .offline
        case .timedOut: return .timedOut
        case .unauthenticated: return .notSignedIn
        case .forbidden(.syncNotEnabled): return .syncNotEnabled
        case .forbidden(.reauthRequired), .forbidden(.insufficientScope): return .signInAgain
        case .forbidden(.accountFrozen), .forbidden(.accountDeleted): return .accountUnavailable
        case .rateLimited: return .rateLimited
        case .wipeInProgress: return .wipeInProgress
        case .validation, .invalidRequest: return .invalidRequest
        case .notImplemented: return .unsupported("This feature")
        case .resyncRequired: return .serverProblem
        case .malformedResponse, .responseTooLarge, .unsupportedSchema: return .unreadableResponse
        default: return .serverProblem
        }
    }
}

/// Loads server-derived insights for display. It depends only on `InsightsRepository`: it has no reference to the
/// local store or vault, so fetched data can't overwrite local records. Results are held in memory only.
@Observable
@MainActor
final class BackendIntegrationViewModel {
    private(set) var health: LoadState<Bool> = .idle
    private(set) var account: LoadState<AccountStatus> = .idle
    private(set) var overview: LoadState<OverviewInsight> = .idle
    private(set) var chargesAudit: LoadState<ChargesAuditInsight> = .idle
    private(set) var costOfCredit: LoadState<CostOfCreditInsight> = .idle

    var from: APIDate
    var to: APIDate
    var grouping: Reconciliation.Grouping = .month

    /// The account whose data is currently on screen. Used to make sure nothing from another account lingers.
    private(set) var displayedAccountID: String?

    @ObservationIgnored private let repository: InsightsRepository
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    init(repository: InsightsRepository, from: APIDate, to: APIDate) {
        self.repository = repository; self.from = from; self.to = to
    }

    var isLoading: Bool { task != nil }

    func refresh() {
        task?.cancel()
        generation += 1
        let mine = generation
        clearAll(loading: true)
        task = Task { [weak self] in
            await self?.load(generation: mine)
            if let self, self.generation == mine { self.task = nil }
        }
    }

    func cancel() {
        task?.cancel(); task = nil
        generation += 1
        clearAll(loading: false)
    }

    /// Call when the identity changes: drops everything shown and cancels in-flight work.
    func reset() { cancel(); displayedAccountID = nil }

    // MARK: Loading

    private func current(_ g: Int) -> Bool { g == generation && !Task.isCancelled }

    private func load(generation g: Int) async {
        do {
            let alive = try await repository.health()
            guard current(g) else { return }
            health = .loaded(alive)
        } catch { guard current(g) else { return }; health = failure(error) }

        let me: AccountStatus
        do {
            me = try await repository.account()
            guard current(g) else { return }
            account = .loaded(me); displayedAccountID = me.userID
        } catch {
            guard current(g) else { return }
            // Each section has its own value type, so the failure is applied to each one separately.
            account = failure(error); overview = failure(error); chargesAudit = failure(error); costOfCredit = failure(error)
            return
        }

        // Only ask for sync-dependent data when the account has opted in. Never enrols or consents on the user's behalf.
        guard me.syncEnabled else {
            overview = .failed(.syncNotEnabled); chargesAudit = .failed(.syncNotEnabled); costOfCredit = .failed(.syncNotEnabled)
            return
        }

        if me.supports(.overview) {
            do { let v = try await repository.overview(); guard current(g) else { return }; overview = .loaded(v) }
            catch { guard current(g) else { return }; overview = failure(error) }
        } else { overview = .failed(.unsupported("Overview")) }

        if me.supports(.auditCharges) {
            do { let v = try await repository.chargesAudit(cardID: nil, from: from, to: to); guard current(g) else { return }; chargesAudit = .loaded(v) }
            catch { guard current(g) else { return }; chargesAudit = failure(error) }
        } else { chargesAudit = .failed(.unsupported("Charges audit")) }

        if me.supports(.costOfCredit) {
            do { let v = try await repository.costOfCredit(cardID: nil, from: from, to: to, grouping: grouping); guard current(g) else { return }; costOfCredit = .loaded(v) }
            catch { guard current(g) else { return }; costOfCredit = failure(error) }
        } else { costOfCredit = .failed(.unsupported("Cost of credit")) }
    }

    private func failure<V: Equatable>(_ error: Error) -> LoadState<V> {
        guard let f = IntegrationFailure.from(error) else { return .idle }
        return .failed(f)
    }

    private func clearAll(loading: Bool) {
        health = loading ? .loading : .idle
        account = loading ? .loading : .idle
        overview = loading ? .loading : .idle
        chargesAudit = loading ? .loading : .idle
        costOfCredit = loading ? .loading : .idle
    }
}
