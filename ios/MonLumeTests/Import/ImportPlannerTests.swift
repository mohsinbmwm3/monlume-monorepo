import XCTest
@testable import MonLume

final class ImportPlannerTests: XCTestCase {
    typealias P = ImportPlanner
    private func source(_ s: String = "a") -> P.Source { .init(providerID: ManualImportProvider.id, contentSHA256: s) }
    private func card(_ t: String) -> ParsedCardStatement { guard case .card(let c)? = StatementParser.parse(StatementText(plain: t)) else { fatalError() }; return c }
    private func bank(_ t: String = StatementFixtures.bank) -> ParsedBankStatement { guard case .bank(let c)? = StatementParser.parse(StatementText(plain: t)) else { fatalError() }; return c }
    private func date(_ s: String) -> Date { StatementDate.whole(s)! }
    private var icici: ParsedCardStatement { card(StatementFixtures.icici) }

    @discardableResult private func add(_ s: ParsedCardStatement, to d: inout FinanceData, target: P.CardTarget? = nil, sha: String = "a") throws -> ImportRecord {
        let plan = try P.plan(card: s, target: target ?? .new(name: "Amazon Pay"), source: source(sha), data: d)
        return try P.apply(plan, newCardName: "Amazon Pay", updateBalance: true, source: source(sha), to: &d)
    }

    func testImportingCreatesTheCardStatementAndEntries() throws {
        var d = FinanceData.empty; let r = try add(icici, to: &d)
        let c = try XCTUnwrap(d.cards.first)
        XCTAssertEqual(c.remainingBilled, .rupees(8_618)); XCTAssertEqual(c.limit, .rupees(200_000)); XCTAssertEqual(c.dueDate, date("05/01/2027")); XCTAssertEqual(c.provenance, .verified)
        XCTAssertEqual(d.statements.count, 1); XCTAssertEqual(d.statements[0].lines.count, 10); XCTAssertEqual(d.entries.count, 9)      // the EMI instalment stays on its statement
        XCTAssertEqual(d.origins[BalanceOrigin.key(card: c.id)]?.kind, .imported); XCTAssertEqual(r.minimumDue, .rupees(440))
        XCTAssertEqual(Reconciliation.reconcile(d.statements).count, 1)
    }
    func testTheSameFileOrPeriodIsRefused() throws {
        var d = FinanceData.empty; try add(icici, to: &d); let before = d
        XCTAssertThrowsError(try add(icici, to: &d)); XCTAssertThrowsError(try add(icici, to: &d, target: .existing(d.cards[0].id), sha: "b"))
        XCTAssertEqual(d, before)
    }
    func testDuplicatesAndHandEnteredTransactions() throws {
        var d = FinanceData.empty; try add(icici, to: &d); let id = d.cards[0].id
        var partial = icici; partial.totalDue = nil; partial.lines = Array(partial.lines.prefix(3))
        let plan = try P.plan(card: partial, target: .existing(id), source: source("b"), data: d)
        XCTAssertEqual(plan.duplicateCount, 3); XCTAssertEqual(plan.newCount, 0); XCTAssertFalse(plan.isNewest)
        // Two identical purchases on one day are two purchases.
        partial.lines = [partial.lines[1], partial.lines[1]]; partial.lines[1].id = "second"
        XCTAssertEqual(try P.plan(card: partial, target: .existing(id), source: source("c"), data: d).newCount, 1)

        var m = FinanceData.empty
        m.cards = [CardAccount(id: "c", name: "Mine", limit: nil, remainingBilled: .rupees(1), postedUnbilled: .rupees(7), futureEMIPrincipal: .zero, pending: .zero, dueDate: nil, provenance: .manual)]
        m.entries = [LedgerEntry(id: "e", cardID: "c", date: date("21/11/2026"), title: "Groceries", amount: .rupees(2_500), kind: .purchase, category: "Food", sourceID: "manual", provenance: .manual),
                     LedgerEntry(id: "p", cardID: "c", date: date("20/12/2026"), title: "Paid", amount: .rupees(600), kind: .payment, category: "Transfer", sourceID: "manual", provenance: .manual)]
        let before = m
        let r = try add(icici, to: &m, target: .existing("c"))
        XCTAssertEqual(m.entries.filter { $0.amount == .rupees(2_500) }.count, 1); XCTAssertEqual(m.entries.first { $0.id == "e" }?.title, "Groceries")
        XCTAssertEqual(m.cards[0].remainingBilled, .rupees(8_018)); XCTAssertEqual(m.cards[0].postedUnbilled, .zero)          // the later payment still counts
        XCTAssertEqual(m.origins[BalanceOrigin.key(card: "c")]?.kind, .calculated)
        XCTAssertTrue(P.undo(r.id, in: &m)); XCTAssertEqual(m, before)
    }
    func testAnOlderStatementLeavesTheBalanceAlone() throws {
        var d = FinanceData.empty; try add(icici, to: &d); let c = d.cards[0]
        var old = icici; old.statementDate = date("18/11/2026"); old.periodStart = date("19/10/2026"); old.totalDue = .rupees(10_000)
        try add(old, to: &d, target: .existing(c.id), sha: "old")
        XCTAssertEqual(d.cards[0], c); XCTAssertEqual(d.statements.count, 2)
    }
    func testABalanceTypedAfterTheStatementIsKeptUnlessTheUserAgrees() throws {
        var d = FinanceData.empty
        d.cards = [CardAccount(id: "c", name: "Mine", limit: nil, remainingBilled: .rupees(3_000), postedUnbilled: .zero, futureEMIPrincipal: .zero, pending: .zero, dueDate: nil, provenance: .manual)]
        func plan() throws -> P.CardPlan { try P.plan(card: icici, target: .existing("c"), source: source(), data: d) }
        XCTAssertEqual(try plan().typedLater, .init(date: nil))                                            // typed, no date known
        d.origins[BalanceOrigin.key(card: "c")] = BalanceOrigin(kind: .manual, amount: .rupees(3_000), asOf: date("25/12/2026"))
        XCTAssertEqual(try plan().typedLater, .init(date: date("25/12/2026")))
        d.origins[BalanceOrigin.key(card: "c")]?.asOf = date("10/12/2026"); XCTAssertNil(try plan().typedLater)     // the statement is newer
        d.origins[BalanceOrigin.key(card: "c")] = BalanceOrigin(kind: .calculated, amount: .rupees(3_000), asOf: date("25/12/2026")); XCTAssertNil(try plan().typedLater)   // recorded payments are allowed for
        d.cards[0].remainingBilled = .zero; XCTAssertNil(try plan().typedLater)
    }
    func testAnotherDescriptionOrAnotherCardNumberIsPointedOut() throws {
        var d = FinanceData.empty; try add(icici, to: &d); let id = d.cards[0].id
        var other = icici; other.totalDue = nil; other.lines = [icici.lines[1]]; other.lines[0].title = "Same shop, other wording"; other.lastFour = "0001"
        let p = try P.plan(card: other, target: .existing(id), source: source("b"), data: d)
        XCTAssertEqual(p.newCount, 1); XCTAssertTrue(p.issues.contains { $0.contains("different description") }); XCTAssertTrue(p.wrongCard)
        var s = bank(); let a = BankAccount(id: "a", institution: "Example", name: "Main", lastFour: "0002"); d.bankAccounts = [a]
        d.balances = [AccountBalance(id: "b", accountID: "a", asOf: s.closingDate!, amount: .rupees(1), provenance: .manual, sourceID: "manual")]
        let q = try P.plan(bank: s, target: .existing("a"), source: source("c"), data: d); XCTAssertTrue(q.wrongAccount); XCTAssertTrue(q.issues.contains { $0.contains("same day") })
        s.lastFour = "0002"; XCTAssertFalse(try P.plan(bank: s, target: .existing("a"), source: source("c"), data: d).wrongAccount)
    }
    func testAMismatchIsFlaggedNotVerified() throws {
        var s = icici; s.lines.removeLast(); var d = FinanceData.empty
        XCTAssertTrue(P.issues(s).contains { $0.contains("28.00") })
        try add(s, to: &d); XCTAssertEqual(d.cards[0].provenance, .unknown); XCTAssertEqual(d.statements[0].printedClosingBalance, .rupees(8_618))
    }
    func testUndoOfANewCardLeavesNothing() throws {
        var d = FinanceData.empty; let r = try add(icici, to: &d); P.undo(r.id, in: &d); XCTAssertEqual(d, .empty)
        try add(icici, to: &d); d.cards[0].remainingBilled = .rupees(5); P.undo(d.imports[0].id, in: &d)
        XCTAssertEqual(d.cards.first?.remainingBilled, .rupees(5))           // a later correction by the user stands
    }

    func testBankImportCountsMoneyOnce() throws {
        var d = FinanceData.empty; d.cash = .rupees(120_000)
        let plan = try P.plan(bank: bank(), target: .new(institution: "Example", name: "Main"), source: source(), data: d)
        let r = try P.apply(plan, newAccount: ("Example", "Main"), cashIncludesAccount: true, source: source(), to: &d)
        XCTAssertEqual(d.cash, .rupees(5_000)); XCTAssertEqual(d.totalCash, .rupees(120_000)); XCTAssertEqual(d.bankTransactions.count, 3); XCTAssertEqual(Calculators.netWorth(d).cash, .rupees(120_000))
        P.undo(r.id, in: &d); XCTAssertEqual(d.cash, .rupees(120_000)); XCTAssertTrue(d.bankAccounts.isEmpty && d.balances.isEmpty && d.bankTransactions.isEmpty)
    }
    func testPayingACardFromAnImportedAccount() throws {
        var d = FinanceData.empty; try add(icici, to: &d); let c = d.cards[0].id
        try P.apply(try P.plan(bank: bank(), target: .new(institution: "Example", name: "Main"), source: source("b"), data: d), newAccount: ("Example", "Main"), cashIncludesAccount: false, source: source("b"), to: &d)
        let a = d.bankAccounts[0].id
        XCTAssertFalse(Calculators.applyPayment(.rupees(100), toCard: c, in: &d))                  // there is no hand-entered cash
        XCTAssertTrue(Calculators.applyPayment(.rupees(618), toCard: c, from: a, date: date("20/12/2026"), in: &d))
        XCTAssertEqual(d.latestBalance(a)?.amount, .rupees(114_382)); XCTAssertEqual(d.latestBalance(a)?.provenance, .estimated); XCTAssertEqual(d.balances.count, 2); XCTAssertEqual(d.cards[0].remainingBilled, .rupees(8_000))
        // A newer statement supersedes the calculation.
        var next = bank(); next.lines = []; next.closingBalance = .rupees(90_000); next.closingDate = date("31/12/2026")
        try P.apply(try P.plan(bank: next, target: .existing(a), source: source("c"), data: d), newAccount: nil, cashIncludesAccount: false, source: source("c"), to: &d)
        XCTAssertEqual(d.totalCash, .rupees(90_000))
    }

    func testImportsSurviveTheVaultFormatAndSync() throws {
        var d = FinanceData.empty; try add(icici, to: &d)
        try P.apply(try P.plan(bank: bank(), target: .new(institution: "Example", name: "Main"), source: source("b"), data: d), newAccount: ("Example", "Main"), cashIncludesAccount: false, source: source("b"), to: &d)
        let decoded = try JSONDecoder().decode(FinanceData.self, from: JSONEncoder().encode(d)); XCTAssertEqual(decoded, d)
        let wire = RecordMapper.toWire(d, prior: [:], now: Date()); XCTAssertEqual(wire.unsyncable, [])
        XCTAssertFalse(wire.records.values.contains { String(describing: $0).contains("ATM CASH") })     // bank transactions stay on this device
        var other = FinanceData.empty; XCTAssertEqual(RecordMapper.apply(wire.records, to: &other), [])
        XCTAssertEqual(other.totalCash, d.totalCash); XCTAssertEqual(other.bankAccounts, d.bankAccounts); XCTAssertEqual(other.cards[0].remainingBilled, d.cards[0].remainingBilled); XCTAssertEqual(other.statements[0].lines.count, 10)
        let again = RecordMapper.toWire(other, prior: wire.records, now: Date())
        for (k, r) in wire.records { XCTAssertEqual(again.records[k], r, k) }
        var same = d; RecordMapper.apply(wire.records, to: &same); XCTAssertEqual(same.bankTransactions.count, 3); XCTAssertEqual(same.imports, d.imports)
    }
}
