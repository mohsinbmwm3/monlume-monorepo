import XCTest
@testable import MonLume

/// Invented messages in the general shape of bank alerts.
final class BankMessageTests: XCTestCase {
    private let spend = "Rs 1,250.00 spent on your HSBC Credit Card XX9005 on 20-DEC-26 at EXAMPLE BOOKS. Avl Lmt: Rs 88,750.00. Not you? Call us."
    private func parse(_ s: String, file: StaticString = #filePath, line: UInt = #line) -> BankMessage? {
        if case .message(let m) = BankMessageParser.parse(s) { return m }; XCTFail("refused: \(s)", file: file, line: line); return nil
    }
    private func day(_ s: String) -> Date { APIDate(s)!.date }

    func testCardMessages() {
        let a = parse(spend)
        XCTAssertEqual(a?.kind, .cardSpend); XCTAssertEqual(a?.amount, .rupees(1250)); XCTAssertEqual(a?.lastFour, "9005"); XCTAssertEqual(a?.issuer, .hsbc)
        XCTAssertEqual(a?.date, day("2026-12-20")); XCTAssertEqual(a?.title, "EXAMPLE BOOKS"); XCTAssertEqual(a?.available, .rupees(88_750))
        let b = parse("INR 499 spent using ICICI Bank Card XX4821 on 12-Dec-26 on SAMPLE STORE. Avl Limit: INR 1,50,000.50. SMS BLOCK 4821 to 5676766")
        XCTAssertEqual(b?.kind, .cardSpend); XCTAssertEqual(b?.amount, .rupees(499)); XCTAssertEqual(b?.title, "SAMPLE STORE"); XCTAssertEqual(b?.available, Money(paise: 15_000_050)); XCTAssertEqual(b?.issuer, .iciciAmazonPay)
        let c = parse("Payment of Rs.5,000.00 has been received on your RBL Bank Credit Card XX2468 on 10-12-2026. Thank you.")
        XCTAssertEqual(c?.kind, .cardPayment); XCTAssertEqual(c?.lastFour, "2468"); XCTAssertEqual(c?.date, day("2026-12-10")); XCTAssertEqual(c?.issuer, .rbl)
        let d = parse("Refund of Rs 300.00 from SAMPLE CAFE has been credited to your Scapia Federal Credit Card ending 7310 on 11/12/2026.")
        XCTAssertEqual(d?.kind, .cardRefund); XCTAssertEqual(d?.lastFour, "7310")
        let e = parse("Your Scapia Federal Credit Card ending 7310 statement is ready. Total amount due: Rs 12,345.50, Minimum due: Rs 617.28. Pay by 02 Jan 2027.")
        XCTAssertEqual(e?.kind, .statementDue); XCTAssertEqual(e?.amount, Money(paise: 1_234_550)); XCTAssertEqual(e?.minimumDue, Money(paise: 61_728)); XCTAssertEqual(e?.dueDate, day("2027-01-02")); XCTAssertNil(e?.date)
    }

    func testAccountMessages() {
        let a = parse("Your A/c XX6789 is debited by Rs 500.00 on 06-12-26 and credited to SAMPLE SHOP. Avl Bal Rs 1,14,500.00")
        XCTAssertEqual(a?.kind, .accountDebit); XCTAssertEqual(a?.lastFour, "6789"); XCTAssertEqual(a?.available, .rupees(114_500)); XCTAssertEqual(a?.amount, .rupees(500))
        XCTAssertEqual(parse("Rs 2,000 credited to your account XXXX6789 on 07 Dec 2026.")?.kind, .accountCredit)
        XCTAssertEqual(parse("Rs 750.00 spent with your Debit Card XX1111 linked to A/c XX6789 on 07-12-26")?.kind, .accountDebit)
        XCTAssertEqual(parse("Rs 5,000 debited from A/c XX6789 on 07-12-26 for Credit Card payment")?.kind, .accountDebit)
    }

    func testWhatIsNotATransactionIsRefused() {
        func refusal(_ s: String) -> BankMessageParser.Refusal? { if case .refused(let r) = BankMessageParser.parse(s) { r } else { nil } }
        XCTAssertEqual(refusal("123456 is the OTP for Rs 1,250.00 at EXAMPLE BOOKS on HSBC Credit Card XX9005. Do not share it."), .oneTimePassword)
        XCTAssertEqual(refusal("Rs 499 will be debited from A/c XX6789 on 05-01-27 for your subscription"), .notCompleted)
        XCTAssertEqual(refusal("Transaction of Rs 900 on HSBC Credit Card XX9005 was declined"), .notCompleted)
        XCTAssertEqual(refusal("You are eligible for a loan of Rs 5,00,000 on your credit card"), .notCompleted)
        XCTAssertEqual(refusal("Lunch at 1?"), .notRecognised); XCTAssertEqual(refusal("Your credit card has been dispatched"), .notRecognised)
        XCTAssertEqual(BankMessageParser.parse(all: spend + "\n\n\n" + "hello\r\n\r\n" + spend).count, 3)
    }

    // MARK: In the data

    private func imported() throws -> FinanceData {
        var d = FinanceData.empty; try add(StatementFixtures.hsbcMonth(11, opening: 0, spend: 4_000, paid: 0), "nov", to: &d); return d
    }
    private func add(_ text: String, _ sha: String, to d: inout FinanceData) throws {
        let source = ImportPlanner.Source(providerID: "t", contentSHA256: sha)
        switch StatementParser.parse(StatementText(plain: text))! {
        case .card(let c): try ImportPlanner.apply(ImportPlanner.plan(card: c, target: d.cards.first.map { .existing($0.id) } ?? .new(name: "HSBC"), source: source, data: d), newCardName: "HSBC", updateBalance: true, source: source, to: &d)
        case .bank(let b): try ImportPlanner.apply(ImportPlanner.plan(bank: b, target: d.bankAccounts.first.map { .existing($0.id) } ?? .new(institution: "", name: ""), source: source, data: d), newAccount: ("Example", "Savings"), cashIncludesAccount: false, source: source, to: &d)
        }
    }
    private func add(_ s: String, to d: inout FinanceData) throws { let m = parse(s)!; try MessagePlanner.apply(m, date: m.date!, target: MessagePlanner.target(m, in: d)!, to: &d) }

    func testMessagesFillTheGapAndTheNextStatementConfirmsThem() throws {
        var d = try imported(); XCTAssertEqual(d.cards[0].remainingBilled, .rupees(4_000))
        try add("Rs 2,000.00 spent on HSBC Credit Card XX9005 on 04-DEC-26 at EXAMPLE BOOKS.", to: &d)
        try add("Payment of Rs 1,000.00 received on HSBC Credit Card XX9005 on 19-NOV-26.", to: &d)
        try add("Rs 700.00 spent on HSBC Credit Card XX9005 on 20-DEC-26 at SAMPLE CAFE.", to: &d)
        try add("Payment of Rs 900.00 received on HSBC Credit Card XX9005 on 21-DEC-26.", to: &d)
        XCTAssertEqual(d.cards[0].remainingBilled, .rupees(2_100)); XCTAssertEqual(d.cards[0].postedUnbilled, .rupees(2_700))
        XCTAssertTrue(d.entries.filter { $0.sourceID.hasPrefix("msg-") }.allSatisfy { $0.provenance == .estimated })
        // December's statement has the first two. The last two came after it.
        try add(StatementFixtures.hsbcMonth(12, opening: 4_000, spend: 2_000, paid: 1_000), "dec", to: &d)
        XCTAssertEqual(d.entries.count, 5); XCTAssertEqual(d.entries.filter { $0.sourceID.hasPrefix("msg-") }.count, 2)
        XCTAssertEqual(d.cards[0].remainingBilled, .rupees(4_100)); XCTAssertEqual(d.cards[0].postedUnbilled, .rupees(700))
    }

    func testRepeatsAndCoveredPeriodsAddNothing() throws {
        var d = try imported(); try add(spend, to: &d)
        let m = parse(spend)!, t = MessagePlanner.target(m, in: d)!
        XCTAssertEqual(MessagePlanner.status(m, date: m.date!, target: t, in: d), .alreadyRecorded)
        let known = parse("Rs 4,000.00 spent on HSBC Credit Card XX9005 on 05-NOV-26 at EXAMPLE BOOKS.")!, covered = parse("Rs 9.00 spent on HSBC Credit Card XX9005 on 01-NOV-26 at X Y.")!
        XCTAssertEqual(MessagePlanner.status(known, date: known.date!, target: t, in: d), .alreadyRecorded); XCTAssertEqual(MessagePlanner.status(covered, date: covered.date!, target: t, in: d), .onStatement)
        let n = d; XCTAssertThrowsError(try MessagePlanner.apply(m, date: m.date!, target: t, to: &d)); XCTAssertEqual(d, n)
        XCTAssertNil(MessagePlanner.target(parse("Rs 5 spent on HSBC Credit Card XX0000 at SHOP.")!, in: d))
    }

    func testUndoInAnyOrder() throws {
        let start = try imported(); var d = start
        try add(spend, to: &d); try add("Payment of Rs 900.00 received on HSBC Credit Card XX9005 on 21-DEC-26.", to: &d)
        for r in d.imports where r.providerID == "message" { ImportPlanner.undo(r.id, in: &d) }
        XCTAssertEqual(d.cards, start.cards); XCTAssertEqual(d.entries, start.entries); XCTAssertEqual(d.imports, start.imports)
    }

    func testABillMessage() throws {
        var d = try imported(); let m = parse("HSBC Credit Card XX9005 statement: Total amount due Rs 6,000.00, Min due Rs 300.00, due by 28-DEC-2026.")!
        let r = try MessagePlanner.apply(m, date: day("2026-12-13"), target: MessagePlanner.target(m, in: d)!, to: &d)
        XCTAssertEqual(d.cards[0].remainingBilled, .rupees(6_000)); XCTAssertEqual(d.cards[0].dueDate, day("2026-12-28")); XCTAssertEqual(d.origins[BalanceOrigin.key(card: d.cards[0].id)]?.kind, .message)
        ImportPlanner.undo(r.id, in: &d); XCTAssertEqual(d.cards[0].remainingBilled, .rupees(4_000)); XCTAssertEqual(d.cards[0].dueDate, day("2026-11-28"))
    }

    func testAccountMessagesAreReplacedByTheStatement() throws {
        var d = FinanceData.empty; try add(StatementFixtures.bank, "dec", to: &d)
        let id = d.bankAccounts[0].id
        try add("A/c XX6789 debited by Rs 500.00 on 06-12-26 to SAMPLE SHOP. Avl Bal Rs 1,14,500.00", to: &d)
        XCTAssertEqual(d.latestBalance(id)?.amount, .rupees(114_500)); XCTAssertEqual(d.bankTransactions.count, 4)
        let before = d
        try add("Example Cooperative Bank\nAccount Number XXXXXXXX6789\nOpening Balance  1,15,000.00\nDate  Narration  Withdrawal  Deposit  Balance\n07/12/2026  UPI SAMPLE SHOP  500.00  1,14,500.00", "jan", to: &d)
        XCTAssertEqual(d.bankTransactions.count, 4); XCTAssertFalse(d.bankTransactions.contains { $0.sourceID.hasPrefix("msg-") })
        ImportPlanner.undo(d.imports.last!.id, in: &d); XCTAssertEqual(Set(d.bankTransactions), Set(before.bankTransactions)); XCTAssertEqual(d.latestBalance(id)?.amount, .rupees(114_500))
    }
}
