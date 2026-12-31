import XCTest
@testable import MonLume

/// Bank transactions and printed statement details, against servers that do and don't store them.
@MainActor
final class ImportedRecordSyncTests: XCTestCase {
    private let everything: [String: Bool] = ["sync": true, "bankTransactions": true, "statementDetails": true]

    private func fill(_ s: AppStore) throws {
        try s.commit { try Self.importBoth(into: &$0) }
        XCTAssertEqual(s.data.bankTransactions.count, 3); XCTAssertEqual(s.data.statements.count, 1)
    }
    private static func importBoth(into d: inout FinanceData, cardFrom: String = ManualImportProvider.id) throws {
        guard case .card(let c)? = StatementParser.parse(StatementText(plain: StatementFixtures.icici)), case .bank(let b)? = StatementParser.parse(StatementText(plain: StatementFixtures.bank)) else { return XCTFail() }
        let cs = ImportPlanner.Source(providerID: cardFrom, contentSHA256: String(repeating: "ab", count: 32)), bs = ImportPlanner.Source(providerID: ManualImportProvider.id, contentSHA256: String(repeating: "cd", count: 32))
        try ImportPlanner.apply(try ImportPlanner.plan(card: c, target: .new(name: "Amazon Pay"), source: cs, data: d), newCardName: "Amazon Pay", updateBalance: true, source: cs, to: &d)
        try ImportPlanner.apply(try ImportPlanner.plan(bank: b, target: .new(institution: "Example", name: "Main"), source: bs, data: d), newAccount: ("Example", "Main"), cashIncludesAccount: false, source: bs, to: &d)
    }
    private func kinds(_ s: FakeSyncServer) -> [String] { s.mine.records.values.filter { $0.data != nil }.map(\.kind) }

    func testAnOlderServerIsNeverSentWhatItWouldRefuse() async throws {
        let server = FakeSyncServer(), a = try TestDevice(self, server: server)
        try fill(a.store); try await a.turnOn()
        a.sync.includeBankTransactions(true); await a.run()                          // ignored: the server can't store them
        XCTAssertFalse(kinds(server).contains("bankTransaction")); XCTAssertEqual(a.outbox, [])
        let st = try XCTUnwrap(server.mine.records.values.first { $0.kind == "statement" }?.data)
        XCTAssertNil(st["minimumDueMinor"]); XCTAssertNil(st["creditLimitMinor"])
        XCTAssertNotNil(a.store.data.statements[0].minimumDue); XCTAssertEqual(a.store.data.bankTransactions.count, 3)
        // An upgrade doesn't make statements that are already there look edited.
        server.features = everything; await a.run()
        XCTAssertEqual(a.outbox, []); XCTAssertNotNil(a.store.data.statements[0].minimumDue)
    }

    func testBankTransactionsNeedTheirOwnYes() async throws {
        let server = FakeSyncServer(), a = try TestDevice(self, server: server); server.features = everything
        try fill(a.store); try await a.turnOn()
        XCTAssertFalse(kinds(server).contains("bankTransaction"))
        a.sync.includeBankTransactions(true); await a.run()
        XCTAssertEqual(kinds(server).filter { $0 == "bankTransaction" }.count, 3)
        // Turning it off isn't a deletion, and new ones stay here.
        a.sync.includeBankTransactions(false)
        try a.store.commit { var t = $0.bankTransactions[0]; t.id = "local-only"; t.title = "LATER"; $0.bankTransactions.append(t) }
        await a.run()
        XCTAssertEqual(kinds(server).filter { $0 == "bankTransaction" }.count, 3); XCTAssertEqual(a.outbox, [])
        XCTAssertEqual(a.store.data.bankTransactions.count, 4)
    }

    func testASecondDeviceGetsTheDetailsAndDeletionsTravel() async throws {
        let server = FakeSyncServer(), a = try TestDevice(self, server: server), b = try TestDevice(self, server: server); server.features = everything
        try fill(a.store); try await a.turnOn(); a.sync.includeBankTransactions(true); await a.run()
        try await b.turnOn()                                                          // hasn't chosen to upload its own, but still receives
        let x = a.store.data, y = b.store.data
        XCTAssertEqual(Set(y.bankTransactions.map(\.id)), Set(x.bankTransactions.map(\.id)))
        for t in y.bankTransactions { XCTAssertEqual(t, x.bankTransactions.first { $0.id == t.id }) }
        XCTAssertEqual(y.statements, x.statements); XCTAssertEqual(y.sources[0].contentSHA256, x.sources.first { $0.id == y.sources[0].id }?.contentSHA256)
        XCTAssertEqual(y.cards[0].issuer, x.cards[0].issuer); XCTAssertEqual(y.cards[0].lastFour, x.cards[0].lastFour); XCTAssertNotNil(y.cards[0].lastFour)
        XCTAssertEqual(b.outbox, [])
        let doc = try XCTUnwrap(server.mine.records.values.first { $0.kind == "sourceDocument" && ($0.data?["provider"] as? String) == "manual-import" })
        XCTAssertNotNil(doc.data?["importedAt"])
        let gone = x.bankTransactions[0].id
        try a.store.commit { d in d.bankTransactions.removeAll { $0.id == gone } }; await a.run(); await b.run()
        XCTAssertEqual(b.store.data.bankTransactions.count, 2); XCTAssertFalse(b.store.data.bankTransactions.contains { $0.id == gone })
    }
    func testWhatCameFromGmailStaysOnThisDevice() async throws {
        let server = FakeSyncServer(), a = try TestDevice(self, server: server), b = try TestDevice(self, server: server); server.features = everything
        try a.store.commit { try Self.importBoth(into: &$0, cardFrom: GmailImporter.providerID) }
        try await a.turnOn(); a.sync.includeBankTransactions(true); await a.run()
        // The bank statement came from a file and syncs. Nothing read from Gmail does, including the card it created.
        XCTAssertEqual(kinds(server).filter { $0 == "bankTransaction" }.count, 3)
        for k in ["statement", "creditCard", "cardSnapshot", "cardTransaction"] { XCTAssertFalse(kinds(server).contains(k), k) }
        XCTAssertFalse(server.mine.records.values.contains { ($0.data?["provider"] as? String) == "gmail" })
        XCTAssertEqual(a.outbox, []); XCTAssertNotNil(a.store.sync?.heldFromGmail)
        try await b.turnOn()
        XCTAssertEqual(b.store.data.cards.count, 0); XCTAssertEqual(b.store.data.bankTransactions.count, 3)
        // Syncing again doesn't take them away from the device that has them.
        await a.run()
        XCTAssertEqual(a.store.data.statements.count, 1); XCTAssertEqual(a.store.data.cards.count, 1); XCTAssertEqual(a.outbox, [])
    }
}
