import XCTest
@testable import MonLume

@MainActor
final class GmailImporterTests: XCTestCase {
    private let server = FakeGmail()
    private let now = APIDate("2026-12-31")!.date
    private var connected = false, disconnects = 0, revocationWorks = true
    private var token = FakeTokenSource(token: "t")

    private func make(encrypted: Bool = true) -> (GmailImporter, AppStore, MemoryRepository) {
        let (s, r) = MemoryRepository.store(encrypted: encrypted)
        let access = GmailImporter.Access(connect: { self.connected = true }, disconnect: { self.connected = false; self.disconnects += 1; return self.revocationWorks }, hasCredential: { self.connected })
        return (GmailImporter(store: s, access: access, gmail: GmailClient(transport: server, tokens: token, sleep: { _ in }), now: { self.now }), s, r)
    }
    private func ready() async -> (GmailImporter, AppStore, MemoryRepository) { let x = make(); await x.0.connect(); return x }
    private func day(_ s: String) -> Date { APIDate(s)!.date }
    private func mail(_ id: String, _ date: String, _ text: String, from: String = "HSBC <cards@mail.hsbc.co.in>", subject: String = "Your credit card statement", password: String? = nil, verified: Bool = true) -> FakeGmail.Mail {
        .init(id: id, date: day(date), from: from, subject: subject, files: [("statement.pdf", StatementFixtures.pdf(text, password: password))], verified: verified)
    }
    /// Six statements that follow on from each other, newest first, as Gmail lists them.
    private func halfYear(password: String? = nil) -> [FakeGmail.Mail] {
        var opening = 5_000
        return (7...12).map { m in
            defer { opening += 2_000 - 1_000 }
            return mail("m\(m)", String(format: "2026-%02d-13", m), StatementFixtures.hsbcMonth(m, opening: opening, spend: 2_000, paid: 1_000), password: password)
        }.reversed()
    }
    private func scan(_ g: GmailImporter, newOnly: Bool = false) async { g.scan(newOnly: newOnly); await g.wait() }
    private func states(_ g: GmailImporter) -> [String: GmailImporter.ItemState] { Dictionary(uniqueKeysWithValues: g.items.map { (String($0.id.split(separator: "/")[0]), $0.state) }) }

    func testSixMonthsBecomeOneCardWithItsHistory() async throws {
        let (g, s, _) = await ready(); server.mails = halfYear()
        await scan(g)
        XCTAssertEqual(g.items.count, 6); XCTAssertEqual(g.readyCount, 6); XCTAssertTrue(s.data.isConsistent); XCTAssertTrue(s.data.cards.isEmpty)       // nothing is imported by scanning
        XCTAssertEqual(g.importReady(), 6)
        XCTAssertEqual(s.data.cards.count, 1); XCTAssertEqual(s.data.cards[0].lastFour, "9005"); XCTAssertEqual(s.data.cards[0].issuer, .hsbc)
        XCTAssertEqual(s.data.statements.count, 6); XCTAssertEqual(s.data.cards[0].remainingBilled, .rupees(11_000)); XCTAssertEqual(s.data.cards[0].limit, .rupees(100_000))
        XCTAssertTrue(Reconciliation.reconcile(s.data.statements).allSatisfy { $0.status == .reconciled })
        XCTAssertEqual(s.data.statements.max { $0.periodEnd < $1.periodEnd }?.availableLimit, .rupees(89_000))
        XCTAssertTrue(s.data.imports.allSatisfy { $0.providerID == "gmail" })
        XCTAssertTrue(server.query(1)["q"]!.contains("after:\(Int(StatementMail.start(months: 6, now: now).timeIntervalSince1970)) "))
    }

    func testTheNextScanReadsOnlyWhatIsNew() async throws {
        let (g, s, _) = await ready(); server.mails = Array(halfYear().dropFirst())
        await scan(g); g.importReady()
        XCTAssertEqual(server.downloads, 5)
        // A fresh launch: only what was saved is known.
        let again = GmailImporter(store: s, access: .init(connect: {}, disconnect: { true }, hasCredential: { true }), gmail: GmailClient(transport: server, tokens: token), now: { self.now.addingTimeInterval(86_400) })
        await scan(again, newOnly: true); XCTAssertTrue(again.items.isEmpty); XCTAssertEqual(again.message, "No new statements."); XCTAssertEqual(server.downloads, 5)
        server.mails.insert(mail("late", "2026-12-30", StatementFixtures.hsbcMonth(12, opening: 10_000, spend: 2_000, paid: 1_000)), at: 0)
        await scan(again, newOnly: true); XCTAssertEqual(again.readyCount, 1); XCTAssertEqual(server.downloads, 6)
    }

    func testAStatementStillWaitingIsFoundAgain() async throws {
        let (g, s, _) = await ready(); server.mails = [mail("old", "2026-08-13", StatementFixtures.hsbcMonth(8, opening: 0, spend: 500, paid: 0), password: "pw")]
        await scan(g); XCTAssertEqual(states(g)["old"], .locked(wrong: false))
        let again = GmailImporter(store: s, access: nil, gmail: GmailClient(transport: server, tokens: token), now: { self.now })
        await scan(again, newOnly: true); XCTAssertEqual(again.items.count, 1)
        again.dismiss(again.items[0].id)
        await scan(again, newOnly: true); XCTAssertTrue(again.items.isEmpty)
    }

    func testAPasswordOpensTheBanksOtherFilesAndIsNotKept() async throws {
        let (g, s, repo) = await ready(); server.mails = halfYear(password: "secret-99")
        await scan(g); XCTAssertEqual(g.readyCount, 0)
        await g.unlock(g.items[0].id, password: "nope", sameSender: true)
        XCTAssertEqual(g.items.filter { $0.state == .locked(wrong: true) }.count, 1); XCTAssertEqual(g.items.filter { $0.state == .locked(wrong: false) }.count, 5)
        await g.unlock(g.items[0].id, password: "secret-99", sameSender: true)
        XCTAssertEqual(g.readyCount, 6); g.importReady(); XCTAssertEqual(s.data.statements.count, 6)
        let saved = String(decoding: try JSONEncoder().encode(repo.saved!), as: UTF8.self)
        for word in ["secret-99", "Your credit card statement", "mail.hsbc.co.in", "%PDF"] { XCTAssertFalse(saved.contains(word), word) }
    }

    func testForwardedCopiesAndDuplicatesAreNotImportedTwice() async throws {
        let (g, s, _) = await ready(), text = StatementFixtures.hsbcMonth(12, opening: 0, spend: 900, paid: 0)
        var forwarded = mail("fwd", "2026-12-20", text, from: "Me <someone@example.test>", subject: "Fwd: Your credit card statement"); forwarded.nested = true
        server.mails = [forwarded, mail("one", "2026-12-13", text)]
        await scan(g)
        XCTAssertNil(g.items.first { $0.id.hasPrefix("fwd") }?.mail.bank); XCTAssertEqual(g.readyCount, 1)          // a forwarded copy is reviewed, never bulk imported
        g.importReady(); g.refresh()
        XCTAssertEqual(states(g)["one"], .imported); XCTAssertEqual(states(g)["fwd"], .alreadyImported); XCTAssertEqual(s.data.statements.count, 1)
    }

    func testAPretendBankIsNeverImportedWithoutALook() async throws {
        let (g, _, _) = await ready(), text = StatementFixtures.hsbcMonth(12, opening: 0, spend: 900, paid: 0)
        server.mails = [mail("a", "2026-12-20", text, verified: false), mail("b", "2026-12-20", text, from: "cards@hsbc.co.in <x@evil.test>"), mail("c", "2026-12-20", text, from: "x@hsbc.co.in.evil.test")]
        await scan(g)
        XCTAssertEqual(g.items.count, 3); XCTAssertTrue(g.items.allSatisfy { $0.mail.bank == nil }); XCTAssertEqual(g.importReady(), 0)
    }

    func testBadFilesDoNotStopTheOthers() async throws {
        let (g, _, _) = await ready()
        var broken = mail("broken", "2026-12-20", ""); broken.files = [("statement.pdf", Data("%PDF-1.7 broken".utf8))]
        server.mails = [broken, mail("unknown", "2026-12-19", "Some Gym\nMembership statement\n12 Dec 2026  hello"), mail("good", "2026-12-13", StatementFixtures.hsbcMonth(12, opening: 0, spend: 900, paid: 0))]
        await scan(g)
        XCTAssertEqual(states(g)["unknown"], .unrecognised); XCTAssertEqual(g.readyCount, 1)
        if case .failed? = states(g)["broken"] {} else { XCTFail("\(states(g))") }
    }

    func testAnOldStatementNeverReplacesANewerOrTypedBalance() async throws {
        let (g, s, _) = await ready(); server.mails = halfYear()
        await scan(g); g.dismiss(g.items.last!.id); g.importReady()
        let old = mail("lost", "2026-12-29", StatementFixtures.hsbcMonth(7, opening: 5_000, spend: 2_000, paid: 1_000)); server.mails = [old]
        await scan(g); XCTAssertEqual(g.importReady(), 1)
        XCTAssertEqual(s.data.cards[0].remainingBilled, .rupees(11_000)); XCTAssertEqual(s.data.statements.count, 6)

        let (g2, s2, _) = await ready(); server.mails = [halfYear()[1]]; await scan(g2); g2.importReady()
        var c = s2.data.cards[0]; c.remainingBilled = .rupees(77); s2.updateCard(c)                                          // typed today, after December's statement
        server.mails = [halfYear()[0]]; await scan(g2); XCTAssertEqual(g2.importReady(), 1); XCTAssertEqual(s2.data.cards[0].remainingBilled, .rupees(77))
    }

    func testAHandTypedCardMeansAsking() async throws {
        let (g, s, _) = await ready(); s.addCard(name: "My card", limit: nil, billed: .rupees(100)); server.mails = [halfYear()[0]]
        await scan(g); XCTAssertEqual(g.readyCount, 0); XCTAssertEqual(g.items.count, 1)
        if case .ready = g.items[0].state {} else { XCTFail() }
    }

    func testTwoCardsFromOneBankInOneGo() async throws {
        let (g, s, _) = await ready()
        server.mails = halfYear() + [mail("x", "2026-12-13", StatementFixtures.hsbcMonth(12, opening: 0, spend: 300, paid: 0, card: "1111"))]
        await scan(g); XCTAssertEqual(g.importReady(), 7)
        XCTAssertEqual(Set(s.data.cards.compactMap(\.lastFour)), ["9005", "1111"]); XCTAssertEqual(s.data.statements.count, 7)
    }

    func testExpiredAccessStopsTheScanAndKeepsWhatWasFound() async throws {
        let (g, s, _) = await ready(); server.mails = halfYear()
        server.before = { r in r.url!.path.contains("m9/attachments") ? (401, "{}") : nil }
        await scan(g)
        XCTAssertEqual(g.message, GmailError.reconnect.userMessage); XCTAssertEqual(g.readyCount, 3); XCTAssertEqual(g.waitingCount, 3); XCTAssertNil(s.mail?.lastScan)
        server.before = nil; await g.connect(); g.resume(); await g.wait()
        XCTAssertEqual(g.readyCount, 6); XCTAssertNotNil(s.mail?.lastScan)
    }

    func testCancellingAndLeavingTheApp() async throws {
        let (g, _, _) = await ready(); server.mails = halfYear()
        server.before = { [unowned g] r in if r.url!.path.contains("m10/attachments") { await g.cancel() }; return nil }
        await scan(g); await Task.yield()
        XCTAssertFalse(g.isBusy); XCTAssertEqual(g.readyCount, 2); XCTAssertEqual(g.waitingCount, 4)
        server.before = nil; g.leave()
        XCTAssertEqual(g.waitingCount, 6); XCTAssertEqual(g.items.count, 6)
        g.resume(); await g.wait(); XCTAssertEqual(g.readyCount, 6)
        g.clear(); XCTAssertTrue(g.items.isEmpty)
    }

    func testDisconnectingRemovesAccessAndKeepsImports() async throws {
        let (g, s, repo) = await ready(); server.mails = halfYear(); await scan(g); g.importReady()
        revocationWorks = false; await g.disconnect()
        XCTAssertFalse(g.isConnected); XCTAssertFalse(connected); XCTAssertNil(repo.saved?.mail); XCTAssertEqual(s.data.statements.count, 6); XCTAssertTrue(g.items.isEmpty)
        XCTAssertTrue(g.message!.contains("myaccount.google.com"))
        let n = server.requests.count; g.scan(newOnly: false); await g.wait(); XCTAssertEqual(server.requests.count, n)
    }

    func testAccessDoesNotOutliveTheData() async throws {
        let (g, s, _) = await ready(); XCTAssertTrue(connected)
        await g.removeStrayAccess(); XCTAssertTrue(connected)
        s.deleteAllData(); await g.removeStrayAccess(); XCTAssertFalse(connected)
    }

    func testNotOfferedWithoutAVaultOrAClientId() async throws {
        let (g, _, _) = make(encrypted: false); await g.connect(); XCTAssertFalse(connected); XCTAssertFalse(g.isConnected)
        XCTAssertNil(GoogleOAuth.configuration(bundle: Bundle(for: Self.self)))
        XCTAssertFalse(GmailImporter(store: AppStore(repo: MemoryRepository()), access: nil, gmail: nil).isAvailable)
    }

    func testWhichAttachmentsCountAsStatements() {
        func yes(_ f: String, _ s: String = "Your statement") -> Bool { StatementMail.isStatement(filename: f, mimeType: "application/octet-stream", subject: s) }
        XCTAssertTrue(yes("4821XXXX_Dec.pdf")); XCTAssertTrue(yes("Statement_Dec.PDF", "Hello")); XCTAssertTrue(yes("eStatement.pdf", "x")); XCTAssertTrue(yes("dec.csv"))
        XCTAssertFalse(yes("logo.png")); XCTAssertFalse(yes("Most_Important_Terms.pdf")); XCTAssertFalse(yes("ticket.pdf", "Your booking")); XCTAssertFalse(yes("dec.pdf", "Demat holding statement"))
        XCTAssertEqual(StatementMail.domain("\"a@hsbc.co.in\" <b@evil.test>"), "evil.test"); XCTAssertNil(StatementMail.bank(from: "x@nothsbc.co.in"))
    }
}
