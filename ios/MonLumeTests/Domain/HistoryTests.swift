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
    func testPrintedAndEstimatedBalancesStayApart() throws {
        var d = FinanceData.empty; try addCard(F.icici, to: &d, name: "Amazon Pay")
        d.cards[0].remainingBilled = .rupees(8_000); d.cards[0].postedUnbilled = .rupees(250)
        let b = CardHistory.balances(d.cards[0], statements: d.statements)
        XCTAssertEqual(b.statement, .init(amount: .rupees(8_618), asOf: date("18/12/2026"))); XCTAssertEqual(b.estimated, .rupees(8_250))
        XCTAssertNil(CardHistory.balances(d.cards[0], statements: []).statement)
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

final class PrivacySummaryTests: XCTestCase {
    func testItNeverClaimsNothingLeavesWhenSomethingDoes() {
        XCTAssertTrue(PrivacySummary.text(syncing: false, gmail: false).contains("Nothing leaves this device"))
        for (s, g) in [(true, false), (false, true), (true, true)] { XCTAssertFalse(PrivacySummary.text(syncing: s, gmail: g).contains("Nothing leaves")) }
        XCTAssertTrue(PrivacySummary.text(syncing: false, gmail: true).contains("Gmail is connected"))
    }
}
