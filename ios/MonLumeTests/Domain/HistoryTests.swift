import XCTest
@testable import MonLume

final class HistoryTests: XCTestCase {
    typealias F = StatementFixtures
    private func date(_ s: String) -> Date { StatementDate.whole(s)! }
    private func addCard(_ text: String, to d: inout FinanceData, name: String, into id: String? = nil) throws {
        guard case .card(let c)? = StatementParser.parse(StatementText(plain: text)) else { return XCTFail("not a card statement") }
        let s = ImportPlanner.Source(providerID: ManualImportProvider.id, contentSHA256: Hashing.sha256Hex(Data(text.utf8)))
        try ImportPlanner.apply(try ImportPlanner.plan(card: c, target: id.map { .existing($0) } ?? .new(name: name), source: s, data: d), newCardName: name, updateBalance: true, source: s, to: &d)
    }
    private func addBank(_ text: String, to d: inout FinanceData) throws {
        guard case .bank(let b)? = StatementParser.parse(StatementText(plain: text)) else { return XCTFail("not a bank statement") }
        let s = ImportPlanner.Source(providerID: ManualImportProvider.id, contentSHA256: Hashing.sha256Hex(Data(text.utf8))), have = d.bankAccounts.first?.id
        try ImportPlanner.apply(try ImportPlanner.plan(bank: b, target: have.map { .existing($0) } ?? .new(institution: "Example", name: "Main"), source: s, data: d), newAccount: have == nil ? ("Example", "Main") : nil, cashIncludesAccount: false, source: s, to: &d)
    }
    /// July to December: opening 5,000, each month 2,000 spent and 1,000 paid.
    private func halfYear(skipping: Set<Int> = []) throws -> FinanceData {
        var d = FinanceData.empty
        for m in 7...12 where !skipping.contains(m) { try addCard(F.hsbcMonth(m, opening: 5_000 + (m - 7) * 1_000, spend: 2_000, paid: 1_000), to: &d, name: "HSBC", into: d.cards.first?.id) }
        return d
    }

    // MARK: Cards

    func testSixMonthsOfOneCard() throws {
        let d = try halfYear(), id = d.cards[0].id, m = CardHistory.months(card: id, statements: d.statements)
        XCTAssertEqual(m.count, 6); XCTAssertEqual(m.map { $0.totals?.opening }, (5...10).map { .rupees($0 * 1_000) }); XCTAssertEqual(m.map { $0.statement?.printedClosingBalance }, (6...11).map { .rupees($0 * 1_000) })
        XCTAssertTrue(m.allSatisfy { $0.result?.status == .reconciled }); XCTAssertEqual(try XCTUnwrap(m[5].utilisation), 0.11, accuracy: 0.0001)
        let t = CardHistory.trend(statements: d.statements); XCTAssertEqual(t.map(\.owed), (6...11).map { .rupees($0 * 1_000) }); XCTAssertTrue(t.allSatisfy { $0.payments == .rupees(1_000) && $0.spending == .rupees(2_000) && !$0.isPartial })
        XCTAssertEqual(CardHistory.change(t)?.difference, .rupees(5_000))
        XCTAssertEqual(CardHistory.months(card: id, statements: d.statements, count: 3).count, 3)
    }
    func testAMissingMonthIsNamedAndNotFilledIn() throws {
        let d = try halfYear(skipping: [9, 10]), m = CardHistory.months(card: d.cards[0].id, statements: d.statements)
        XCTAssertEqual(m.map(\.isMissing), [false, false, true, true, false, false]); XCTAssertNil(m[2].totals); XCTAssertNil(m[2].utilisation)
        XCTAssertEqual(m.map { CardHistory.index($0.date) % 12 }, [7, 8, 9, 10, 11, 0])
        let t = CardHistory.trend(statements: d.statements); XCTAssertEqual(t[2].owed, .zero); XCTAssertTrue(t[2].isPartial); XCTAssertEqual(CardHistory.change(t)?.difference, .rupees(5_000))
    }
    func testACardAddedLaterIsNotNewDebt() throws {
        var d = try halfYear(); try addCard(F.icici, to: &d, name: "Amazon Pay")          // December only
        let t = CardHistory.trend(statements: d.statements), other = try XCTUnwrap(d.cards.last?.id)
        XCTAssertEqual(t.last?.owed, .rupees(11_000 + 8_618)); XCTAssertTrue(t.dropLast().allSatisfy { $0.missingCards == [other] }); XCTAssertNil(CardHistory.change(t))
        XCTAssertEqual(t.last?.netCharges, .rupees(590))                                   // 400 interest, 100 fee, 90 GST
        XCTAssertEqual(t.last?.spending, .rupees(2_000 + 3_528 - 500))
        XCTAssertEqual(CardHistory.trend(statements: d.statements, cardID: other).count, 1); XCTAssertEqual(CardHistory.trend(statements: []), [])
    }
    func testUtilisationNeedsThatStatementsOwnLimit() throws {
        var d = FinanceData.empty; try addCard(F.hsbc, to: &d, name: "HSBC"); d.cards[0].limit = .rupees(100_000)
        XCTAssertNil(CardHistory.months(card: d.cards[0].id, statements: d.statements)[0].utilisation)
        XCTAssertFalse(CardHistory.isNewerExpected(after: d.statements[0], now: date("10/01/2027"))); XCTAssertTrue(CardHistory.isNewerExpected(after: d.statements[0], now: date("20/01/2027")))
    }
    func testTheThreeBalancesStayApart() throws {
        var d = FinanceData.empty; try addCard(F.icici, to: &d, name: "Amazon Pay")
        d.cards[0].remainingBilled = .rupees(8_000); d.cards[0].postedUnbilled = .rupees(250)
        let o = BalanceOrigin(kind: .calculated, amount: .rupees(8_000)), b = CardHistory.balances(d.cards[0], statements: d.statements, origin: o)
        XCTAssertEqual(b.statement?.amount, .rupees(8_618)); XCTAssertEqual(b.statement?.asOf, date("18/12/2026")); XCTAssertEqual(b.estimated, .rupees(8_250)); XCTAssertNil(b.provider)
        XCTAssertNil(CardHistory.balances(d.cards[0], statements: d.statements, origin: .init(kind: .imported, amount: .rupees(8_618))).provider)      // a statement isn't the bank confirming today's balance
        XCTAssertEqual(CardHistory.balances(d.cards[0], statements: [], origin: .init(kind: .provider, amount: .rupees(7), asOf: date("21/12/2026"))).provider?.amount, .rupees(7))
    }
    func testInstalmentsAreReadWithoutInventingAPrincipal() throws {
        var d = FinanceData.empty; try addCard(F.icici, to: &d, name: "Amazon Pay")
        let e = CardHistory.instalments(card: d.cards[0].id, statements: d.statements)
        XCTAssertEqual(e.map(\.title), ["PHONE EMI"]); XCTAssertEqual(e[0].billed, 3); XCTAssertEqual(e[0].total, 12); XCTAssertEqual(e[0].remaining, 9); XCTAssertEqual(e[0].amount, .rupees(5_000))
        XCTAssertEqual(d.cards[0].futureEMIPrincipal, .zero); XCTAssertTrue(d.emiPlans.isEmpty)
    }

    // MARK: Bank

    private let january = """
    Example Cooperative Bank
    Account Number XXXXXXXX6789
    Opening Balance  1,15,000.00
    Date  Narration  Withdrawal  Deposit  Balance
    05/12/2026  UPI SAMPLE SHOP  1,000.00  1,14,000.00
    02/01/2027  SALARY EXAMPLE LTD  1,00,000.00  2,14,000.00
    """
    func testConsecutiveBankStatementsAddUp() throws {
        var d = FinanceData.empty; try addBank(F.bank, to: &d); let a = d.bankAccounts[0].id
        XCTAssertEqual(BankHistory.checks(a, d), [])                                       // nothing to compare the first one with
        try addBank(january, to: &d)
        let c = try XCTUnwrap(BankHistory.checks(a, d).first); XCTAssertTrue(c.isReconciled); XCTAssertEqual(c.moneyIn, .rupees(100_000)); XCTAssertEqual(c.moneyOut, .rupees(1_000))     // the later row of 5 December counts too
        let m = BankHistory.months(a, d); XCTAssertEqual(m.map(\.transactions.count), [1, 4]); XCTAssertEqual(m[1].moneyOut, .rupees(36_000)); XCTAssertEqual(m[1].transactions.first?.title, "UPI SAMPLE SHOP")
        XCTAssertEqual(BankHistory.months(a, d, matching: " rent ").flatMap(\.transactions).count, 1)
    }
    func testAGapBetweenBankStatementsIsReported() throws {
        var d = FinanceData.empty; try addBank(F.bank, to: &d)
        try addBank(january.replacingOccurrences(of: "1,15,000.00", with: "90,000.00").replacingOccurrences(of: "1,14,000.00", with: "89,000.00").replacingOccurrences(of: "2,14,000.00", with: "1,89,000.00").replacingOccurrences(of: "05/12/2026", with: "01/01/2027"), to: &d)
        XCTAssertEqual(BankHistory.checks(d.bankAccounts[0].id, d).map(\.unexplained), [.rupees(-25_000)])
    }
}

// MARK: Account Aggregator, against an invented one

private final class FictionalAggregator: AggregatorConnection {
    var status = AggregatorConsent.Status.active, revoked = false, calls = 0
    var answer: AggregatedStatement
    let terms: ConsentTerms
    init(_ a: AggregatedStatement, _ t: ConsentTerms) { answer = a; terms = t }
    func requestConsent(_ t: ConsentTerms) async throws -> (consentID: String, approvalPage: URL) { ("c1", URL(string: "https://aggregator.example.test/approve")!) }
    func consent(_ id: String) async throws -> AggregatorConsent { .init(id: id, status: revoked ? .revoked : status, terms: terms) }
    func accounts(_ id: String) async throws -> [AggregatedAccount] { [.init(id: "ref-1", institution: "Example Cooperative Bank", maskedNumber: "XXXXXX6789")] }
    func statement(_ id: String, account: String, from: Date, to: Date) async throws -> AggregatedStatement { calls += 1; return answer }
    func revoke(_ id: String) async throws { revoked = true }
}

final class AccountAggregatorTests: XCTestCase {
    private func date(_ s: String) -> Date { StatementDate.whole(s)! }
    private lazy var terms = ConsentTerms(purpose: "Personal finance", from: date("01/07/2026"), to: date("31/12/2026"), expires: date("30/06/2027"))
    private lazy var good = AggregatedStatement(balance: "115000.00", balanceAsOf: date("31/12/2026"), rows: [
        .init(id: "1", date: date("03/12/2026"), narration: "RENT TRANSFER", amount: "30000.00", isCredit: false, balance: "120000.00"),
        .init(id: "2", date: date("05/12/2026"), narration: "ATM CASH", amount: "5000", isCredit: false, balance: "115000.00")])
    private func provider(_ c: FictionalAggregator, now: String = "31/12/2026") -> AccountAggregatorProvider { let n = date(now); return .init(connection: c, now: { n }) }
    private func request(_ from: String = "01/12/2026") -> ProviderRequest { .accounts(consentID: "c1", from: date(from), to: date("31/12/2026")) }

    func testRecordsGoThroughTheSameImport() async throws {
        let p = provider(FictionalAggregator(good, terms)), docs = try await p.fetch(request()), again = try await p.fetch(request())
        XCTAssertEqual(docs, again.map { x in var y = x; y.document = docs[0].document; return y })                       // the same answer has the same identity
        guard case .bank(let b) = docs[0].document else { return XCTFail() }
        XCTAssertEqual(b.lastFour, "6789"); XCTAssertEqual(b.closingBalance, .rupees(115_000)); XCTAssertEqual(b.openingBalance, .rupees(150_000)); XCTAssertEqual(b.balanceBreaks, 0); XCTAssertEqual(docs[0].source.origin, .provider)
        var d = FinanceData.empty
        try ImportPlanner.apply(try ImportPlanner.plan(bank: b, target: .new(institution: "Example", name: "Main"), source: docs[0].source, data: d), newAccount: ("Example", "Main"), cashIncludesAccount: false, source: docs[0].source, to: &d)
        XCTAssertEqual(d.bankTransactions.count, 2)
        XCTAssertThrowsError(try ImportPlanner.plan(bank: b, target: .existing(d.bankAccounts[0].id), source: docs[0].source, data: d))
    }
    func testConsentIsCheckedBeforeAnythingIsFetched() async throws {
        let c = FictionalAggregator(good, terms)
        func refused(_ p: AccountAggregatorProvider, _ r: ProviderRequest, _ e: AggregatorError, line: UInt = #line) async {
            do { _ = try await p.fetch(r); XCTFail("fetched", line: line) } catch { XCTAssertEqual(error as? AggregatorError, e, line: line) }
        }
        for s in [AggregatorConsent.Status.pending, .paused, .expired, .rejected] { c.status = s; await refused(provider(c), request(), .consentNotActive) }
        c.status = .active
        await refused(provider(c, now: "01/07/2027"), request(), .consentNotActive)          // still says active, but the date has passed
        await refused(provider(c), request("01/01/2026"), .consentNotActive)                 // earlier than agreed
        try await c.revoke("c1"); await refused(provider(c), request(), .consentNotActive)
        XCTAssertEqual(c.calls, 0)
    }
    func testAnswersThatBreakTheTermsOrTheFormatAreRefusedWhole() async throws {
        let c = FictionalAggregator(good, terms)
        for (row, e) in [(AggregatedStatement.Row(id: "3", date: date("01/11/2026"), narration: "EARLY", amount: "1.00", isCredit: true, balance: nil), AggregatorError.notInConsent),
                         (.init(id: "3", date: date("06/12/2026"), narration: "BAD", amount: "1e5", isCredit: true, balance: nil), .malformed), (.init(id: "3", date: date("06/12/2026"), narration: "NEG", amount: "-1.00", isCredit: true, balance: nil), .malformed)] {
            c.answer = good; c.answer.rows.append(row)
            do { _ = try await provider(c).fetch(request()); XCTFail(row.narration) } catch { XCTAssertEqual(error as? AggregatorError, e) }
        }
    }
    func testTheAppStillSaysItIsNotConnected() {
        for p in PlannedProviders.all { guard case .notConnected = p.status else { return XCTFail(p.id) } }
    }
}

final class PrivacySummaryTests: XCTestCase {
    func testItNeverClaimsNothingLeavesWhenSomethingDoes() {
        XCTAssertTrue(PrivacySummary.text(syncing: false, gmail: false).contains("Nothing leaves this device"))
        for (s, g) in [(true, false), (false, true), (true, true)] { XCTAssertFalse(PrivacySummary.text(syncing: s, gmail: g).contains("Nothing leaves")) }
        XCTAssertTrue(PrivacySummary.text(syncing: false, gmail: true).contains("Gmail is connected"))
    }
}
