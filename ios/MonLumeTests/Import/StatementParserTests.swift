import XCTest
@testable import MonLume

final class StatementParserTests: XCTestCase {
    typealias F = StatementFixtures
    private func card(_ s: String, file: StaticString = #filePath, line: UInt = #line) throws -> ParsedCardStatement {
        guard case .card(let c)? = StatementParser.parse(StatementText(plain: s)) else { XCTFail("not a card statement", file: file, line: line); throw CocoaError(.coderInvalidValue) }
        return c
    }
    private func day(_ d: Date?) -> String? { d.map { APIDate(date: $0).string } }

    func testICICI() throws {
        let s = try card(F.icici)
        XCTAssertEqual(s.issuer, .iciciAmazonPay); XCTAssertEqual(s.lastFour, "4821")
        XCTAssertEqual([day(s.statementDate), day(s.dueDate), day(s.periodStart)], ["2026-12-18", "2027-01-05", "2026-11-19"])
        XCTAssertEqual([s.openingBalance, s.totalDue, s.minimumDue, s.creditLimit], [.rupees(10_000), .rupees(8_618), .rupees(440), .rupees(200_000)])
        XCTAssertEqual(s.lines.map(\.category), [.payment, .purchase, .purchase, .refund, .emiInstalment, .financeInterest, .gst, .lateFee, .gst, .purchase])
        XCTAssertEqual(s.lines[4].instalment, .init(number: 3, total: 12))
        XCTAssertEqual(s.lines[1].title.lowercased(), "example grocers bangalore in"); XCTAssertEqual(s.unreadRows, [])
        XCTAssertEqual(s.difference, .zero)
    }
    func testScapia() throws {
        let s = try card(F.scapia)
        XCTAssertEqual(s.issuer, .scapiaFederal); XCTAssertEqual(s.lastFour, "7310"); XCTAssertEqual(day(s.dueDate), "2027-01-02"); XCTAssertEqual(day(s.periodStart), "2026-11-16")
        XCTAssertEqual(s.minimumDue, Money(paise: 61_728)); XCTAssertEqual(s.lines.map(\.direction), [.debit, .debit, .credit]); XCTAssertEqual(s.lines.map(\.category), [.purchase, .purchase, .refund])
        XCTAssertEqual(s.lines[0].title.lowercased(), "example airways"); XCTAssertEqual(s.difference, .zero)
    }
    func testHSBCDatesWithoutAYear() throws {
        let s = try card(F.hsbc)
        XCTAssertEqual(s.issuer, .hsbc); XCTAssertEqual(s.lines.map { day($0.date) }, ["2026-11-15", "2026-11-20"]); XCTAssertEqual(s.lines.map(\.category), [.purchase, .payment]); XCTAssertEqual(s.difference, .zero)
        let january = try card(F.hsbc.replacingOccurrences(of: "12 DEC 2026", with: "12 JAN 2027").replacingOccurrences(of: "15NOV", with: "28DEC").replacingOccurrences(of: "20NOV", with: "05JAN"))
        XCTAssertEqual(january.lines.map { day($0.date) }, ["2026-12-28", "2027-01-05"])
    }
    func testRBL() throws {
        let s = try card(F.rbl)
        XCTAssertEqual(s.issuer, .rbl); XCTAssertEqual(s.lastFour, "2468"); XCTAssertEqual(s.lines.map(\.category), [.purchase, .annualFee, .gst]); XCTAssertEqual(s.minimumDue, .rupees(100)); XCTAssertEqual(s.difference, .zero)
    }
    func testSBI() throws {
        let s = try card(F.sbi)
        XCTAssertEqual(s.issuer, .sbi); XCTAssertEqual(s.lastFour, "1357"); XCTAssertEqual(s.lines.map(\.direction), [.debit, .credit, .debit, .debit])
        XCTAssertEqual(s.lines.first?.title, "EXAMPLE GROCERS PUNE")                 // the reference number is not part of the description
        XCTAssertEqual(s.openingBalance, .rupees(2_000)); XCTAssertEqual(s.totalDue, .rupees(3_354)); XCTAssertEqual(s.minimumDue, .rupees(200)); XCTAssertEqual(s.difference, .zero)
        XCTAssertEqual(day(s.statementDate), "2026-12-18"); XCTAssertEqual(day(s.dueDate), "2027-01-07")
    }
    func testBankDirectionsComeFromTheRunningBalance() throws {
        guard case .bank(let b)? = StatementParser.parse(StatementText(plain: F.bank)) else { return XCTFail() }
        XCTAssertEqual(b.lines.map(\.direction), [.credit, .debit, .debit]); XCTAssertEqual(b.lastFour, "6789"); XCTAssertEqual(b.institution, "Example Cooperative Bank")
        XCTAssertEqual(b.closingBalance, .rupees(115_000)); XCTAssertEqual(day(b.closingDate), "2026-12-05"); XCTAssertEqual(b.balanceBreaks, 0)
        // Newest first gives the same answer.
        var l = F.bank.split(separator: "\n").map(String.init); let tail = Array(l.suffix(3).reversed()); l.removeLast(3)
        guard case .bank(let r)? = StatementParser.parse(StatementText(plain: (l + tail).joined(separator: "\n"))) else { return XCTFail() }
        XCTAssertEqual(r.lines.map(\.amount), b.lines.map(\.amount)); XCTAssertEqual(r.closingBalance, b.closingBalance)
        // A missing row shows up as a break.
        guard case .bank(let gap)? = StatementParser.parse(StatementText(plain: F.bank.split(separator: "\n").filter { !$0.contains("RENT") }.joined(separator: "\n"))) else { return XCTFail() }
        XCTAssertEqual(gap.balanceBreaks, 1)
    }
    func testBankLayoutsInCommonUse() throws {
        func read(_ t: String, pdf: Bool) throws -> ParsedBankStatement {
            var text = StatementText(plain: t)
            if pdf { guard case .text(let x) = try StatementFileReader.read(F.pdf(t)) else { throw ProviderError.unrecognised(layout: "") }; text = x }
            guard case .bank(let b)? = StatementParser.parse(text) else { throw ProviderError.unrecognised(layout: "") }
            return b
        }
        for pdf in [false, true] {
            let a = try read(F.bankReferenceColumns, pdf: pdf)
            XCTAssertEqual(a.lines.map(\.amount), [.rupees(1_250), .rupees(90_000), Money(paise: 1_234_550)], "pdf \(pdf)")
            XCTAssertEqual(a.lines.map(\.direction), [.debit, .credit, .debit]); XCTAssertEqual(a.closingBalance, Money(paise: 12_640_450)); XCTAssertEqual(a.lastFour, "1234")
            XCTAssertEqual(a.balanceBreaks, 0); XCTAssertEqual(a.unreadRows, []); XCTAssertEqual(a.openingBalance, .rupees(50_000))

            let b = try read(F.bankNumberedRows, pdf: pdf)
            XCTAssertEqual(b.lines.map(\.amount), [.rupees(450), .rupees(60_000), .rupees(5_000)], "pdf \(pdf)"); XCTAssertEqual(b.lines.map(\.direction), [.debit, .credit, .debit])
            XCTAssertEqual(b.issuer, .iciciAmazonPay); XCTAssertEqual(b.lastFour, "4455"); XCTAssertEqual(b.balanceBreaks, 0); XCTAssertEqual(b.unreadRows, []); XCTAssertEqual(b.openingBalance, .rupees(10_000))
            XCTAssertTrue(b.lines[0].title.contains("EXAMPLE CAFE")); XCTAssertFalse(b.lines[0].title.contains("0.00"))

            let c = try read(F.bankOverdrawn, pdf: pdf)
            XCTAssertEqual(c.lines.map(\.balanceAfter), [.rupees(-500), .rupees(1_500)], "pdf \(pdf)"); XCTAssertEqual(c.lines.map(\.direction), [.debit, .credit])
            XCTAssertEqual(c.balanceBreaks, 0); XCTAssertEqual(c.closingBalance, .rupees(1_500))
        }
    }
    func testCSV() throws {
        guard case .card(let c)? = CSVStatementParser.parse(F.cardCSV) else { return XCTFail() }
        XCTAssertEqual(c.lines.map(\.amount), [Money(paise: 125_050), .rupees(500)]); XCTAssertEqual(c.lines.map(\.direction), [.debit, .credit]); XCTAssertEqual(c.difference, .zero)
        guard case .bank(let b)? = CSVStatementParser.parse(F.bankCSV) else { return XCTFail() }
        XCTAssertEqual(b.lines.map(\.direction), [.debit, .credit]); XCTAssertTrue(b.lines[0].title.contains("\"")); XCTAssertEqual(b.openingBalance, .rupees(10_000)); XCTAssertEqual(b.closingBalance, .rupees(9_800))
        XCTAssertNil(CSVStatementParser.parse("a,b\n1,2"))
    }
    func testAnUnreadableTransactionRowIsReportedNotDropped() throws {
        let s = try card(F.rbl + "\n05 Dec 2026  EXAMPLE SHOP 45.10 pending review")
        XCTAssertEqual(s.unreadRows.count, 1); XCTAssertEqual(s.lines.count, 3)
    }
    func testFullCardNumbersNeverSurviveAndTheLayoutRevealsNothing() {
        let t = StatementText(plain: "Card 4111 1111 1111 4821  JANE EXAMPLE\n20/11/2026  4111111111114821 SHOP  1,234.56")
        XCTAssertFalse(t.joined.contains("4111")); XCTAssertTrue(t.joined.contains("4821"))
        let layout = StatementText(plain: "Total Amount Due  8,618.00\nJANE EXAMPLE  20/11/2026").anonymisedLayout
        for secret in ["8,618", "8618", "JANE", "EXAMPLE", "20/11"] { XCTAssertFalse(layout.contains(secret), secret) }
        XCTAssertTrue(layout.lowercased().contains("total amount due"))
    }

    // MARK: Whose statement, and what each line is

    func testAnIssuerNamedInsideTransactionsDoesNotDecideTheFormat() throws {
        let s = try card(F.hsbc.replacingOccurrences(of: "EXAMPLE BOOKS MUMBAI", with: "ICICI CREDIT CARD EXAMPLE"))
        XCTAssertEqual(s.issuer, .hsbc); XCTAssertEqual(s.difference, .zero)
        XCTAssertEqual(try card(F.hsbc + "\nPay from any bank: ICICI Bank credit card NEFT, RBL credit card NEFT").issuer, .hsbc)
        let bank = F.bank.replacingOccurrences(of: "RENT TRANSFER", with: "ICICI CREDIT CARD BILL") + "\nAsk about our Example credit card"
        guard case .bank(let b)? = StatementParser.parse(StatementText(plain: bank)) else { return XCTFail("a bank statement was read as a card statement") }
        XCTAssertEqual(b.issuer, .other); XCTAssertEqual(b.closingBalance, .rupees(115_000)); XCTAssertEqual(b.balanceBreaks, 0)
        XCTAssertEqual(BankStatementParser.issuer(StatementText(plain: "Warbler Cooperative Bank")), .other)
    }
    func testMoneyComingBackIsNotSpendingOrAPayment() {
        let c = LineClassifier.category
        for t in ["UPI REFUND EXAMPLE FOODS", "IMPS CASHBACK", "SAMPLE STORE CHARGEBACK"] { XCTAssertEqual(c(t, .credit), .refund, t) }
        for t in ["PAYMENT REVERSAL", "NEFT RETURNED", "CHEQUE DISHONOURED", "REFUND REVERSED EXAMPLE", "REVERSAL OF PAYMENT"] { XCTAssertEqual(c(t, .debit), .adjustment, t) }
        for t in ["LATE FEE REVERSAL", "GST REVERSAL", "FINANCE CHARGES WAIVED"] { XCTAssertEqual(c(t, .credit), .reversal, t) }
        XCTAssertEqual(c("PAYMENT RETURN CHARGES", .debit), .otherFee); XCTAssertEqual(c("BBPS PAYMENT RECEIVED", .credit), .payment); XCTAssertEqual(c("AMAZON PAY EMI CONVERSION", .credit), .emiConversion)
        XCTAssertEqual(c("RETURN GIFTS SHOP", .debit), .purchase); XCTAssertEqual(c("UPI EXAMPLE CAFE", .debit), .purchase)
    }
}

final class StatementFileReaderTests: XCTestCase {
    typealias F = StatementFixtures
    func testAPDFParsesLikeItsText() throws {
        for (name, text) in [("icici", F.icici), ("scapia", F.scapia), ("hsbc", F.hsbc), ("rbl", F.rbl), ("sbi", F.sbi)] {
            guard case .text(let t) = try StatementFileReader.read(F.pdf(text)), case .card(let a)? = StatementParser.parse(t), case .card(let b)? = StatementParser.parse(StatementText(plain: text)) else { XCTFail(name); continue }
            XCTAssertEqual(a.lines.map(\.amount), b.lines.map(\.amount), name); XCTAssertEqual(a.lines.map(\.title), b.lines.map(\.title), name)
            XCTAssertEqual([a.totalDue, a.minimumDue, a.openingBalance], [b.totalDue, b.minimumDue, b.openingBalance], name); XCTAssertEqual(a.dueDate, b.dueDate, name); XCTAssertEqual(a.difference, .zero, name)
        }
        guard case .text(let t) = try StatementFileReader.read(F.pdf(F.bank)), case .bank(let b)? = StatementParser.parse(t) else { return XCTFail() }
        XCTAssertEqual(b.closingBalance, .rupees(115_000)); XCTAssertEqual(b.lines.map(\.direction), [.credit, .debit, .debit])
    }
    func testPasswordProtectedPDF() throws {
        let d = F.pdf(F.rbl, password: "synthetic-1")
        XCTAssertThrowsError(try StatementFileReader.read(d)) { XCTAssertEqual($0 as? StatementFileReader.Failure, .passwordNeeded) }
        XCTAssertThrowsError(try StatementFileReader.read(d, password: "nope")) { XCTAssertEqual($0 as? StatementFileReader.Failure, .wrongPassword) }
        guard case .text(let t) = try StatementFileReader.read(d, password: "synthetic-1") else { return XCTFail() }
        XCTAssertTrue(t.contains("EXAMPLE PHARMACY"))
    }
    func testFilesThatArentStatements() {
        func failure(_ d: Data) -> StatementFileReader.Failure? { do { _ = try StatementFileReader.read(d); return nil } catch { return error as? StatementFileReader.Failure } }
        XCTAssertEqual(failure(Data()), .unreadable); XCTAssertEqual(failure(Data([0x50, 0x4B, 3, 4, 0])), .unsupported); XCTAssertEqual(failure(Data([0xD0, 0xCF, 0x11, 0xE0])), .unsupported)
        XCTAssertEqual(failure(Data("%PDF-1.7 broken".utf8)), .unreadable); XCTAssertEqual(failure(Data(count: StatementFileReader.maxBytes + 1)), .tooLarge)
        XCTAssertEqual(failure(F.pdf(" ")), .scanned)
    }
    func testProviderReportsAnUnknownLayoutWithoutItsContents() async throws {
        do { _ = try await ManualImportProvider().fetch(.file(F.pdf("Quarterly newsletter\nHello JANE  99.10"), password: nil)); XCTFail() }
        catch ProviderError.unrecognised(let layout) { XCTAssertFalse(layout.contains("JANE")); XCTAssertFalse(layout.contains("99.10")) }
        let docs = try await ManualImportProvider().fetch(.file(Data(F.cardCSV.utf8), password: nil))
        XCTAssertEqual(docs.count, 1); XCTAssertEqual(docs[0].source.contentSHA256.count, 64)
    }
}
