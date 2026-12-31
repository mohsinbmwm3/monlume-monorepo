import Foundation

/// What MonLume needs from an authorised Account Aggregator route, whoever supplies it. NOTHING IMPLEMENTS THIS YET: the app isn't connected to
/// any bank, and shows that. It exists so a provider can be added by writing one adapter, with the consent rules and mapping already tested.
///
/// The adapter would talk to the licensed party's service. Bank sign-in and OTPs happen with the aggregator, never in MonLume.
protocol AggregatorConnection {
    /// Asks for consent. The user approves it in the aggregator's own page or app.
    func requestConsent(_ terms: ConsentTerms) async throws -> (consentID: String, approvalPage: URL)
    func consent(_ id: String) async throws -> AggregatorConsent
    func accounts(_ consentID: String) async throws -> [AggregatedAccount]
    func statement(_ consentID: String, account: String, from: Date, to: Date) async throws -> AggregatedStatement
    func revoke(_ consentID: String) async throws
}

struct ConsentTerms: Equatable {
    var purpose: String
    var from: Date
    var to: Date
    var expires: Date
}

struct AggregatorConsent: Equatable {
    enum Status: String { case pending, active, paused, revoked, expired, rejected }
    var id: String
    var status: Status
    var terms: ConsentTerms

    /// The status can lag, so the dates are checked as well.
    func allows(from: Date, to: Date, now: Date) -> Bool { status == .active && now < terms.expires && from >= terms.from && to <= terms.to && from <= to }
}

struct AggregatedAccount: Equatable, Identifiable {
    var id: String                    // the aggregator's own reference, not an account number
    var institution: String
    var maskedNumber: String
}

struct AggregatedStatement: Equatable {
    struct Row: Equatable { var id: String, date: Date, narration: String, amount: String, isCredit: Bool, balance: String? }
    var balance: String               // decimal text, as sent; never a floating-point number
    var balanceAsOf: Date
    var rows: [Row]
}

enum AggregatorError: Error, Equatable { case consentNotActive, notInConsent, malformed }

/// Turns an aggregator's answer into the same `ParsedBankStatement` a statement file produces, so duplicate checks, preview and undo are shared.
struct AccountAggregatorProvider: FinancialDataProvider {
    static let id = "account-aggregator"
    var connection: any AggregatorConnection
    var now: () -> Date = Date.init
    var descriptor: ProviderDescriptor {
        ProviderDescriptor(id: Self.id, name: "Bank accounts (Account Aggregator)", kind: .accountAggregator, status: .ready, isAuthoritative: true, detail: "Balances and transactions from your bank, with your consent.")
    }

    func fetch(_ request: ProviderRequest) async throws -> [ProvidedDocument] {
        guard case .accounts(let consentID, let from, let to) = request else { return [] }
        guard try await connection.consent(consentID).allows(from: from, to: to, now: now()) else { throw AggregatorError.consentNotActive }
        var out: [ProvidedDocument] = []
        for a in try await connection.accounts(consentID) {
            try Task.checkCancellation()
            let s = try await connection.statement(consentID, account: a.id, from: from, to: to)
            let parsed = try Self.parse(s, account: a, from: from, to: to)
            // Identifies this answer, so fetching the same thing twice is recognised like importing the same file twice.
            let content = ([a.id, s.balance, "\(s.balanceAsOf.timeIntervalSince1970)"] + s.rows.map { "\($0.id)|\($0.amount)|\($0.isCredit)|\($0.balance ?? "")" }).joined(separator: "\n")
            out.append(ProvidedDocument(document: .bank(parsed), source: .init(providerID: Self.id, contentSHA256: Hashing.sha256Hex(Data(content.utf8)), origin: .provider)))
        }
        return out
    }

    static func parse(_ s: AggregatedStatement, account: AggregatedAccount, from: Date, to: Date) throws -> ParsedBankStatement {
        let head = StatementText(plain: account.institution)
        var out = ParsedBankStatement(issuer: BankStatementParser.issuer(head), institution: String(account.institution.prefix(80)))
        let digits = account.maskedNumber.filter(\.isNumber)
        out.lastFour = digits.count >= 4 ? String(digits.suffix(4)) : nil
        guard let closing = Money.parse(s.balance) else { throw AggregatorError.malformed }
        let rows = try s.rows.map { r -> BankStatementParser.Candidate in
            guard let amount = Money.parse(r.amount), amount.paise > 0 else { throw AggregatorError.malformed }
            guard r.date >= from, r.date <= to else { throw AggregatorError.notInConsent }       // more than was agreed to: refuse it, don't store it
            let balance = try r.balance.map { b -> Money in guard let m = Money.parse(b) else { throw AggregatorError.malformed }; return m }
            return .init(date: r.date, title: StatementText.maskNumbers(r.narration), amount: amount, hint: r.isCredit ? .credit : .debit, balance: balance, ref: "provider")
        }
        BankStatementParser.assemble(rows, into: &out)
        out.closingBalance = closing; out.closingDate = s.balanceAsOf
        return out
    }
}
