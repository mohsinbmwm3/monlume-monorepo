import XCTest
@testable import MonLume

/// An in-memory stand-in for the sync backend, faithful to the parts of its contract the client depends on (versions, idempotency,
/// deleted ids, insert-only kinds, epochs, cursors). Lets tests lose answers, go offline or restart at exact moments. The real backend
/// is exercised separately in `LiveSyncTests`.
final class FakeSyncServer: HTTPTransport {
    struct Record { var kind: String, id: String, version: Int, data: [String: Any]?, revision: Int }
    struct Tenant {
        var state = "not_enrolled", consent: Int?, epoch = 1, revision = 0, wipePending = false, status = "active"
        var records: [String: Record] = [:], done: [String: (hash: Data, version: Int)] = [:]
    }
    private let lock = NSRecursiveLock()
    var tenants: [String: Tenant] = [:]
    var user = "user-a"
    var cursorKey = "k1"
    var pageSize = 100
    var requiredConsent = 1
    var features: [String: Bool] = ["sync": true]          // an older server unless a test says otherwise
    // Faults
    var offline = false
    var loseAnswers = 0                       // the next N pushes are applied, but the answer never arrives
    var contention = 0                        // the next N mutations answer CONTENTION
    var reject: [String: String] = [:]        // recordId → invalid code
    var status: (path: String, code: Int, body: String)?
    var onRequest: ((String) -> Void)?
    private(set) var log: [String] = []
    private(set) var pushed: [[String: Any]] = []

    var mine: Tenant { get { tenants[user] ?? Tenant() } set { tenants[user] = newValue } }
    func count(_ s: String) -> Int { log.filter { $0 == s }.count }
    func live(_ key: String) -> [String: Any]? { mine.records[key]?.data }

    /// Another device's write.
    func put(_ kind: String, _ id: String, _ data: [String: Any]?) {
        var t = mine; t.revision += 1
        t.records["\(kind)/\(id)"] = Record(kind: kind, id: id, version: (t.records["\(kind)/\(id)"]?.version ?? 0) + 1, data: data, revision: t.revision)
        mine = t
    }
    func finishWipe() { var t = Tenant(); t.epoch = mine.epoch + 1; t.state = "disabled"; mine = t }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let what = "\(request.httpMethod ?? "GET") \(request.url!.path)"
        onRequest?(what)
        return try answer(request, what)
    }

    private func answer(_ request: URLRequest, _ what: String) throws -> (Data, HTTPURLResponse) {
        lock.lock(); defer { lock.unlock() }
        if offline { throw URLError(.notConnectedToInternet) }
        log.append(what)
        func reply(_ code: Int, _ o: Any) throws -> (Data, HTTPURLResponse) {
            (try JSONSerialization.data(withJSONObject: o), HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!)
        }
        func fail(_ code: Int, _ c: String) throws -> (Data, HTTPURLResponse) { try reply(code, ["error": ["code": c, "message": "x", "requestId": "r"]]) }
        if let s = status, what == s.path { return try fail(s.code, s.body) }
        let body = try request.httpBody.map { try JSONSerialization.jsonObject(with: $0) as! [String: Any] } ?? [:]
        let q = Dictionary(uniqueKeysWithValues: (URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        let stamp = "2026-12-31T00:00:00.000Z"
        var t = mine
        func sync() -> [String: Any] {
            var s: [String: Any] = ["state": t.state, "epoch": t.epoch, "wipePending": t.wipePending, "requiredConsentVersion": requiredConsent]
            if let c = t.consent { s["consentVersion"] = c }
            return s
        }
        func cursor(_ r: Int) -> String { "\(cursorKey)|\(user)|\(t.epoch)|\(r)" }

        switch what {
        case "GET /v1/me":
            return try reply(200, ["user": ["userId": user, "status": t.status, "createdAt": stamp], "sync": sync(), "capabilities": features, "schemaVersion": 1,
                                   "supportedSchemaVersions": [1], "limits": ["maxMutationsPerBatch": 25, "maxRequestBytes": 131072, "maxPageSize": 100, "maxRecords": 5000]])
        case "PUT /v1/sync/consent":
            if t.wipePending { return try fail(409, "WIPE_IN_PROGRESS") }
            t.state = body["state"] as! String; t.consent = body["consentVersion"] as? Int; mine = t
            return try reply(200, ["sync": sync()])
        case "DELETE /v1/sync/data":
            t.state = "disabled"; t.wipePending = true; mine = t
            return try reply(202, ["status": "scheduled", "syncDisabled": true])
        case "DELETE /v1/account":
            t.status = "deletion_pending"; mine = t
            return try reply(202, ["status": "deletion_pending", "accessFrozen": true])
        default: break
        }
        guard t.status == "active" else { return try fail(403, "ACCOUNT_FROZEN") }
        guard t.state == "enabled" else { return try fail(403, "SYNC_NOT_ENABLED") }

        switch what {
        case "POST /v1/sync/push":
            var results: [[String: Any]] = []
            for m in body["mutations"] as! [[String: Any]] {
                pushed.append(m)
                let id = m["mutationId"] as! String, kind = m["kind"] as! String, rid = m["recordId"] as! String, key = "\(kind)/\(rid)", base = m["baseVersion"] as! Int
                let hash = try JSONSerialization.data(withJSONObject: m, options: .sortedKeys), op = m["operation"] as! String
                func out(_ status: String, _ more: [String: Any]) { results.append(["mutationId": id, "status": status].merging(more) { $1 }) }
                if let d = t.done[id] {
                    if d.hash == hash { out("duplicate", ["version": d.version]) } else { out("invalid", ["error": ["code": "IDEMPOTENCY_KEY_REUSED"]]) }
                    continue
                }
                if contention > 0 { contention -= 1; out("conflict", ["error": ["code": "CONTENTION"]]); continue }
                if let code = reject[rid] { out("invalid", ["error": ["code": code]]); continue }
                let have = t.records[key]
                if (have?.version ?? 0) != base || (have != nil && have!.data == nil) {
                    var more: [String: Any] = ["error": ["code": have?.data == nil && have != nil ? "RECORD_DELETED" : "VERSION_CONFLICT"]]
                    if let h = have {
                        more["serverRecord"] = ["kind": h.kind, "recordId": h.id, "version": h.version, "deleted": h.data == nil, "data": h.data as Any? ?? NSNull(), "revision": h.revision, "updatedAt": stamp]
                    }
                    out("conflict", more); continue
                }
                let data = m["data"] as? [String: Any]
                if op == "delete", have == nil { out("invalid", ["error": ["code": "NOT_FOUND"]]); continue }
                if op == "upsert", have != nil, ["statement", "correction", "sourceDocument"].contains(kind) { out("invalid", ["error": ["code": "IMMUTABLE_RECORD"]]); continue }
                if let c = data?["cardId"] as? String, t.records["creditCard/\(c)"]?.data == nil { out("invalid", ["error": ["code": "REFERENCE_NOT_FOUND"]]); continue }
                t.revision += 1
                t.records[key] = Record(kind: kind, id: rid, version: base + 1, data: op == "delete" ? nil : data, revision: t.revision)
                t.done[id] = (hash, base + 1)
                out("accepted", ["version": base + 1, "revision": t.revision])
            }
            mine = t
            if loseAnswers > 0 { loseAnswers -= 1; throw URLError(.networkConnectionLost) }
            return try reply(200, ["schemaVersion": 1, "results": results, "highWaterRevision": t.revision, "epoch": t.epoch])
        case "GET /v1/sync/pull":
            let p = (q["cursor"] ?? cursor(0)).split(separator: "|").map(String.init)
            guard p.count == 4, p[0] == cursorKey, p[1] == user else { return try fail(400, "INVALID_CURSOR") }
            guard Int(p[2]) == t.epoch else { return try fail(410, "RESYNC_REQUIRED") }
            let all = t.records.values.filter { $0.revision > Int(p[3])! }.sorted { $0.revision < $1.revision }, page = Array(all.prefix(pageSize))
            return try reply(200, ["changes": page.map { r -> [String: Any] in
                var c: [String: Any] = ["revision": r.revision, "kind": r.kind, "recordId": r.id, "version": r.version, "operation": r.data == nil ? "delete" : "upsert", "updatedAt": stamp, "schemaVersion": 1]
                if let d = r.data { c["data"] = d }
                return c
            }, "nextCursor": cursor(page.last?.revision ?? Int(p[3])!), "hasMore": all.count > page.count, "highWaterRevision": t.revision, "epoch": t.epoch])
        case "GET /v1/sync/snapshot":
            let start = Int(q["cursor"] ?? "0")!, all = t.records.values.sorted { "\($0.kind)/\($0.id)" < "\($1.kind)/\($1.id)" }, page = Array(all.dropFirst(start).prefix(pageSize))
            let more = start + page.count < all.count
            return try reply(200, ["epoch": t.epoch, "snapshotRevision": t.revision, "hasMore": more, "nextCursor": more ? "\(start + page.count)" as Any : NSNull(),
                                   "resumeCursor": more ? NSNull() : cursor(t.revision) as Any,
                                   "records": page.filter { $0.data != nil }.map { ["kind": $0.kind, "recordId": $0.id, "version": $0.version, "schemaVersion": 1, "data": $0.data!, "updatedAt": stamp] as [String: Any] }])
        default: return try fail(404, "NOT_FOUND")
        }
    }
}

/// One simulated installation: its own encrypted vault on disk, its own store, its own sync service.
@MainActor
final class TestDevice {
    let files: ProtectedFileStore
    let ring: VaultKeyring
    let client: APIClient
    var now = Date(timeIntervalSince1970: 1_798_700_000)
    private(set) var store: AppStore
    private(set) var sync: SyncService

    init(_ test: XCTestCase, client: APIClient) throws {
        files = TestSupport.tempStore(test); try files.prepare()
        ring = TestSupport.keyring().0
        self.client = client
        let s = AppStore(repo: Self.repo(files, ring)); s.startEmpty()
        store = s
        sync = SyncService(store: s, client: client)
        rebuild()
    }
    convenience init(_ test: XCTestCase, server: FakeSyncServer) throws { try self.init(test, client: NetTest.client(server, retry: .none)) }

    static func repo(_ files: ProtectedFileStore, _ ring: VaultKeyring) -> FinanceRepository {
        EncryptedFinanceRepository(store: EncryptedRecordStore(files: files, vaultID: "test-vault", keyring: ring), keyring: ring)
    }
    private func rebuild() { sync = SyncService(store: store, client: client, now: { [unowned self] in self.now }) }

    /// Kills the app and starts it again: everything in memory is gone, only the encrypted files remain.
    func relaunch() { sync.cancel(); store = AppStore(repo: Self.repo(files, ring)); rebuild() }

    func turnOn(upload: Bool = true) async throws {
        try await sync.enableSync(acknowledgingServerReadable: true)
        sync.approveInitialUpload(upload)
        await run()
    }
    func run() async { sync.syncNow(); await sync.waitUntilIdle() }
    var outbox: [SyncMetadata.OutboxEntry] { store.sync?.outbox ?? [] }
}

enum Contract {
    struct Item: Decodable {
        var kind: RecordKind, recordId: String, data: WireRecord
        enum K: String, CodingKey { case kind, recordId, data }
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: K.self)
            kind = try c.decode(RecordKind.self, forKey: .kind); recordId = try c.decode(String.self, forKey: .recordId)
            data = try XCTUnwrap(try ServerRecordDTO.optionalPayload(kind: kind, in: c, key: .data))
        }
    }
    struct File: Decodable { var records: [Item] }

    static func bytes(file: StaticString = #filePath) throws -> Data {
        var root = URL(fileURLWithPath: "\(file)")
        for _ in 0..<4 { root = root.deletingLastPathComponent() }
        return try Data(contentsOf: root.appendingPathComponent("contracts/records/records.v1.json"))
    }
    static func records() throws -> [Item] { try JSONDecoder().decode(File.self, from: bytes()).records }
    static func keyed() throws -> [String: WireRecord] { Dictionary(uniqueKeysWithValues: try records().map { (RecordMapper.key($0.kind, $0.recordId), $0.data) }) }
}
