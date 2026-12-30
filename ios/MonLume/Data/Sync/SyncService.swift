import Foundation
import Observation

/// Orchestrates consent, push, pull, snapshot resync, conflicts and cloud lifecycle against the backend.
///
/// Guarantees (and limits):
///  - Local edits become outbox entries inside `AppStore.save()`, in the same encrypted commit as the edit.
///  - Every mutation keeps one durable UUID for all retries; a push whose answer was lost is simply sent again.
///  - A pulled page is applied to local data and the cursor/mirror advance in ONE `AppStore.save()`; a crash re-pulls the same page.
///  - Nothing is uploaded until the user has consented AND chosen to upload existing data.
///  - Stale mutations (baseVersion > 0) can never recreate deleted or wiped records: the server answers `conflict`, and the
///    client turns that into a user decision. Deleted ids are never reused.
///  - The client cannot repair server-side limits (non-transactional snapshots, read-then-write statement uniqueness).
@Observable
@MainActor
final class SyncService {
    private(set) var phase: SyncPhase = .off
    private(set) var progress: String?

    @ObservationIgnored private let store: AppStore
    @ObservationIgnored private let client: APIClient
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let requiredConsentVersionFallback = 1

    init(store: AppStore, client: APIClient, now: @escaping () -> Date = Date.init) {
        self.store = store; self.client = client; self.now = now
        refreshPhase()
    }

    var meta: SyncMetadata? { store.sync }
    var isBusy: Bool { task != nil }

    // MARK: Consent

    /// Explicit, versioned consent. Enabling does NOT upload anything: the user must still choose what to do with existing data.
    func enableSync(acknowledgingServerReadable: Bool) async throws {
        guard acknowledgingServerReadable else { throw APIError.invalidRequest("consent not acknowledged") }
        guard !store.isDemo else { setPhase(.blocked(.demoData)); throw APIError.invalidRequest("demo data") }
        let me = try await client.send(Endpoints.me)
        try SupportedSchema.check(me.schemaVersion)
        let version = me.sync.requiredConsentVersion ?? requiredConsentVersionFallback
        let res = try await client.send(try Endpoints.consent(enabled: true, version: version))
        var m = store.sync ?? SyncMetadata()
        if let old = m.accountID, old != me.user.userId { setPhase(.blocked(.accountMismatch)); throw APIError.invalidRequest("account mismatch") }
        m.accountID = me.user.userId; m.enabled = res.sync.state == "enabled"; m.consentVersion = res.sync.consentVersion
        m.epoch = res.sync.epoch; m.wipePending = res.sync.wipePending
        store.sync = m; store.save()
        refreshPhase()
    }

    /// Withdraws consent: stops syncing and drops the outbox and mirror. Local data is untouched; cloud data stays until a wipe.
    func withdrawConsent() async throws {
        cancel()
        let version = store.sync?.consentVersion ?? requiredConsentVersionFallback
        _ = try await client.send(try Endpoints.consent(enabled: false, version: version))
        guard var m = store.sync else { return }
        m.enabled = false; m.initialUploadApproved = false; m.outbox = []; m.conflicts = []; m.mirror = [:]; m.cursor = nil; m.remoteOnly = [:]
        store.sync = m; store.save(); refreshPhase()
    }

    func approveInitialUpload(_ upload: Bool) {
        guard var m = store.sync, m.enabled else { return }
        m.initialUploadApproved = upload; m.initialChoiceMade = true
        store.sync = m
        store.save()                         // with upload approved, this save also queues the existing local data
        refreshPhase()
    }

    /// Deletes the cloud copies (sync is switched off by the server). Local data is kept. Needs a recent sign-in.
    func wipeCloud() async throws {
        cancel()
        _ = try await client.send(Endpoints.wipeCloudData)
        guard var m = store.sync else { return }
        m.enabled = false; m.initialUploadApproved = false; m.outbox = []; m.conflicts = []; m.mirror = [:]; m.cursor = nil
        m.remoteOnly = [:]; m.tombstones = []; m.wipePending = true
        store.sync = m; store.save(); refreshPhase()
    }

    /// Freezes the account on the server. Needs a fresh sign-in with the account-delete scope. Local data is kept.
    func deleteAccount() async throws {
        cancel()
        _ = try await client.send(Endpoints.deleteAccount)
        store.sync = SyncMetadata(); store.save(); setPhase(.off)
    }

    // MARK: Running

    func syncNow() {
        guard task == nil, let m = store.sync, m.enabled else { return }
        guard !store.isDemo else { setPhase(.blocked(.demoData)); return }
        guard store.storeFailure == nil else { setPhase(.blocked(.locked)); return }
        generation += 1; let g = generation
        task = Task { [weak self] in
            await self?.run(generation: g)
            if let self, self.generation == g { self.task = nil; self.progress = nil }
        }
    }

    /// Stops in-flight work (account switch, lock, sign-out). Persisted outbox state is untouched.
    func cancel() { task?.cancel(); task = nil; generation += 1; progress = nil; refreshPhase() }

    /// Waits for the current run (for tests and for "sync now" buttons that need to await).
    func waitUntilIdle() async { if let t = task { await t.value } }

    private func current(_ g: Int) -> Bool { g == generation && !Task.isCancelled }

    private func run(generation g: Int) async {
        do {
            setPhase(.syncing("Checking your account")); progress = "Checking your account"
            let me = try await client.send(Endpoints.me)
            guard current(g) else { return }
            try SupportedSchema.check(me.schemaVersion)
            guard var m = store.sync else { return }
            if let id = m.accountID, id != me.user.userId { setPhase(.blocked(.accountMismatch)); return }
            guard me.sync.state == "enabled" else {
                m.enabled = false; m.wipePending = me.sync.wipePending; store.sync = m; store.save()
                setPhase(me.sync.wipePending ? .blocked(.wipePending) : .off); return
            }
            if let e = m.epoch, e != me.sync.epoch { m.epoch = me.sync.epoch; m.cursor = nil; store.sync = m }   // new epoch: resync from a snapshot
            guard m.initialChoiceMade else { setPhase(.needsUploadDecision); return }     // nothing moves until the user chooses

            // Capture first so edits made while offline are queued, then push, then pull (pull also detects what push raced with).
            if var meta = store.sync { SyncCapture.capture(data: store.data, meta: &meta, now: now()); store.sync = meta; store.save() }
            if store.sync?.initialUploadApproved == true || (store.sync?.outbox.isEmpty == false) { try await push(generation: g) }
            guard current(g) else { return }
            try await pull(generation: g)
            guard current(g) else { return }
            guard var done = store.sync else { return }
            done.lastSyncAt = now(); done.lastError = nil; store.sync = done; store.save()
            refreshPhase()
        } catch {
            guard current(g) else { return }
            handle(error)
        }
    }

    // MARK: Push

    private func nextBatch(_ m: SyncMetadata) -> [SyncMetadata.OutboxEntry] {
        let ready = m.outbox.filter { $0.rejectedCode == nil }
            .sorted { (a, b) in
                let ta = RecordMapper.split(a.key).map { $0.0.pushTier } ?? 9, tb = RecordMapper.split(b.key).map { $0.0.pushTier } ?? 9
                // Deletes go last, in reverse dependency order; upserts go in dependency order.
                if a.operation != b.operation { return a.operation == .upsert }
                if ta != tb { return a.operation == .upsert ? ta < tb : ta > tb }
                return a.createdAt < b.createdAt
            }
        var batch: [SyncMetadata.OutboxEntry] = []
        for e in ready {
            guard batch.count < Endpoints.SyncLimits.maxMutationsPerBatch else { break }
            let trial = batch + [e]
            if let dtos = try? trial.map(dto), let body = try? JSONEncoder().encode(PushRequestDTO(mutations: dtos)), body.count > Endpoints.SyncLimits.maxRequestBytes { break }
            batch.append(e)
        }
        return batch
    }

    private func dto(_ e: SyncMetadata.OutboxEntry) throws -> PushMutationDTO {
        guard let (kind, id) = RecordMapper.split(e.key) else { throw APIError.invalidRequest("key") }
        let data = try e.payload.map { try WireRecord.decode(kind: kind, json: $0) }
        return PushMutationDTO(mutationId: e.id, kind: kind, recordId: id, baseVersion: e.baseVersion, operation: e.operation, data: data)
    }

    private func push(generation g: Int) async throws {
        while current(g), let m = store.sync {
            let batch = nextBatch(m)
            if batch.isEmpty { return }
            setPhase(.syncing("Uploading \(m.pendingCount) changes")); progress = "Uploading \(m.pendingCount) changes"
            // Mark as possibly sent BEFORE the request so a crash mid-flight never re-ids or edits an entry the server may have applied.
            var marked = m
            for i in marked.outbox.indices where batch.contains(where: { $0.id == marked.outbox[i].id }) { marked.outbox[i].sentOnce = true; marked.outbox[i].attempts += 1 }
            store.sync = marked; store.save()
            let response: PushResponseDTO
            response = try await client.send(try Endpoints.push(try batch.map(dto)))     // on failure the entries stay queued with their ids
            guard current(g) else { return }
            try apply(results: response, for: batch)
        }
    }

    private func apply(results: PushResponseDTO, for batch: [SyncMetadata.OutboxEntry]) throws {
        guard var m = store.sync else { return }
        guard results.results.count == batch.count else { throw APIError.malformedResponse }
        for (entry, res) in zip(batch, results.results) {
            guard res.mutationId == entry.id || res.mutationId == nil else { throw APIError.malformedResponse }
            guard let idx = m.outbox.firstIndex(where: { $0.id == entry.id }) else { continue }
            switch res.status {
            case .accepted, .duplicate:
                if entry.operation == .delete {
                    m.mirror[entry.key] = nil
                    if !m.tombstones.contains(entry.key) { m.tombstones.append(entry.key) }
                } else if let v = res.version, let bytes = entry.payload, let h = entry.hash {
                    m.mirror[entry.key] = .init(version: v, hash: h, json: bytes)
                }
                m.outbox.remove(at: idx)
            case .conflict:
                let serverBytes = res.serverRecord?.data.flatMap { try? RecordMapper.canonicalBytes($0, includeAsOf: true) }
                m.conflicts.append(.init(id: entry.id, key: entry.key, code: res.error?.code ?? "VERSION_CONFLICT", operation: entry.operation, mine: entry.payload,
                                         serverVersion: res.serverRecord?.version, server: serverBytes, serverDeleted: res.serverRecord?.deleted ?? (res.error?.code == "RECORD_DELETED")))
                m.outbox.remove(at: idx)
            case .invalid:
                if res.error?.code == "SYNC_NOT_ENABLED" || res.error?.code == "ACCOUNT_INACTIVE" { m.outbox[idx].sentOnce = false; throw APIError.forbidden(.syncNotEnabled) }
                m.outbox[idx].rejectedCode = res.error?.code ?? "INVALID"
            }
        }
        m.epoch = results.epoch
        store.sync = m; store.save()
    }

    // MARK: Pull and snapshot

    private func pull(generation g: Int) async throws {
        if store.sync?.cursor == nil && (store.sync?.mirror.isEmpty ?? true) { try await snapshotResync(generation: g); return }
        while current(g) {
            let cursor = store.sync?.cursor
            setPhase(.syncing("Downloading changes")); progress = "Downloading changes"
            let page: PullResponseDTO
            do { page = try await client.send(Endpoints.pull(cursor: cursor)) }
            catch APIError.resyncRequired { try await snapshotResync(generation: g); return }
            guard current(g) else { return }
            try applyPulled(page)
            if !page.hasMore { return }
        }
    }

    /// Applies a page to the mirror and local data, and advances the cursor, in one commit.
    private func applyPulled(_ page: PullResponseDTO) throws {
        guard var m = store.sync else { return }
        for c in page.changes {
            try SupportedSchema.check(c.schemaVersion)
            let key = RecordMapper.key(c.kind, c.recordId)
            if let have = m.mirror[key], have.version >= c.version { continue }       // our own write, or an older replay
            switch c.operation {
            case .upsert:
                guard let rec = c.data, let bytes = try? RecordMapper.canonicalBytes(rec, includeAsOf: true), let h = SyncCapture.hash(rec) else { throw APIError.malformedResponse }
                m.mirror[key] = .init(version: c.version, hash: h, json: bytes)
                m.tombstones.removeAll { $0 == key }
            case .delete:
                m.mirror[key] = nil; m.remoteOnly[key] = nil
                if !m.tombstones.contains(key) { m.tombstones.append(key) }
            }
        }
        m.cursor = page.nextCursor; m.epoch = page.epoch
        rebuildLocal(&m)
        store.sync = m; store.save()
    }

    private func snapshotResync(generation g: Int) async throws {
        setPhase(.syncing("Refreshing from the cloud")); progress = "Refreshing from the cloud"
        var records: [SnapshotRecordDTO] = [], cursor: String?, resume: String?, epoch = store.sync?.epoch
        var pages = 0
        repeat {
            let p = try await client.send(Endpoints.snapshot(cursor: cursor))
            guard current(g) else { return }
            records += p.records; cursor = p.nextCursor; resume = p.resumeCursor; epoch = p.epoch; pages += 1
            if !p.hasMore { break }
        } while pages < 200
        guard var m = store.sync else { return }
        var mirror: [String: SyncMetadata.Mirrored] = [:]
        for r in records {
            try SupportedSchema.check(r.schemaVersion)
            guard let bytes = try? RecordMapper.canonicalBytes(r.data, includeAsOf: true), let h = SyncCapture.hash(r.data) else { throw APIError.malformedResponse }
            mirror[RecordMapper.key(r.kind, r.recordId)] = .init(version: r.version, hash: h, json: bytes)
        }
        // A queued change for a record the server no longer has (deleted or wiped) must not silently recreate it: ask the user.
        for e in m.outbox where e.rejectedCode == nil && e.baseVersion > 0 && mirror[e.key] == nil {
            m.conflicts.append(.init(id: e.id, key: e.key, code: "RECORD_GONE", operation: e.operation, mine: e.payload, serverVersion: nil, server: nil, serverDeleted: true))
        }
        let goneIDs = Set(m.conflicts.map(\.id))
        m.outbox.removeAll { goneIDs.contains($0.id) }
        m.mirror = mirror; m.cursor = resume; m.epoch = epoch
        m.tombstones = []
        rebuildLocal(&m)
        store.sync = m; store.save()
        // Writes that raced the snapshot are delivered by pulling from `resumeCursor` (the caller's loop does this).
        if resume != nil { try await pull(generation: g) }
    }

    /// Server mirror overlaid with local pending changes becomes the app's data. Keys with a queued or conflicted local change keep their local value.
    private func rebuildLocal(_ m: inout SyncMetadata) {
        var recs: [String: WireRecord] = [:]
        m.remoteOnly = [:]
        for (k, mirrored) in m.mirror {
            guard let (kind, _) = RecordMapper.split(k), let r = try? WireRecord.decode(kind: kind, json: mirrored.json) else { continue }
            recs[k] = r
        }
        let local = RecordMapper.toWire(store.data, prior: SyncCapture.priorRecords(m), now: now())
        // Local-only records (not on the server yet, not deleted there) must survive: "download only" never discards local data.
        let tomb = Set(m.tombstones)
        for (k, r) in local.records where recs[k] == nil && m.mirror[k] == nil && !tomb.contains(k) { recs[k] = r }
        for e in m.outbox where e.rejectedCode == nil { recs[e.key] = e.operation == .delete ? nil : local.records[e.key] ?? recs[e.key] }
        for c in m.conflicts { if let r = local.records[c.key] { recs[c.key] = r } }
        var data = store.data
        let remote = RecordMapper.apply(recs, to: &data)
        for k in remote { if let r = recs[k], let b = try? RecordMapper.canonicalBytes(r, includeAsOf: true) { m.remoteOnly[k] = b } }
        store.data = data
    }

    // MARK: Conflicts

    enum Resolution { case keepMine, keepServer }

    /// User-directed resolution. "Keep mine" re-queues the local change on top of the server's current version with a NEW mutation id
    /// (never for a deleted/wiped record: that needs a new record id). "Keep server" discards the local change.
    func resolve(_ conflictID: String, _ choice: Resolution) {
        guard var m = store.sync, let i = m.conflicts.firstIndex(where: { $0.id == conflictID }) else { return }
        let c = m.conflicts.remove(at: i)
        switch choice {
        case .keepMine:
            if c.serverDeleted || c.serverVersion == nil {
                // The record no longer exists in the cloud. Re-uploading means creating it again (baseVersion 0) under a new id; the user opted in.
                m.mirror[c.key] = nil
                if c.operation == .upsert, let bytes = c.mine, let (kind, id) = RecordMapper.split(c.key), let rec = try? WireRecord.decode(kind: kind, json: bytes) {
                    let newID = id + "-r" + String(UUID().uuidString.prefix(6).lowercased())
                    m.outbox.append(.init(id: UUID().uuidString.lowercased(), key: RecordMapper.key(kind, newID), operation: .upsert, baseVersion: 0, payload: bytes, hash: SyncCapture.hash(rec), createdAt: now()))
                    m.lastError = "Re-created as a new record because the cloud copy was deleted."
                }
            } else if let v = c.serverVersion {
                if c.operation == .delete { m.outbox.append(.init(id: UUID().uuidString.lowercased(), key: c.key, operation: .delete, baseVersion: v, payload: nil, hash: nil, createdAt: now())) }
                else if let bytes = c.mine, let (kind, _) = RecordMapper.split(c.key), let rec = try? WireRecord.decode(kind: kind, json: bytes) {
                    m.outbox.append(.init(id: UUID().uuidString.lowercased(), key: c.key, operation: .upsert, baseVersion: v, payload: bytes, hash: SyncCapture.hash(rec), createdAt: now()))
                }
                if let s = c.server, let (kind, _) = RecordMapper.split(c.key), let rec = try? WireRecord.decode(kind: kind, json: s), let h = SyncCapture.hash(rec) {
                    m.mirror[c.key] = .init(version: v, hash: h, json: s)          // the server's current version is the new base
                }
            }
        case .keepServer:
            if let v = c.serverVersion, let s = c.server, let (kind, _) = RecordMapper.split(c.key), let rec = try? WireRecord.decode(kind: kind, json: s), let h = SyncCapture.hash(rec) {
                m.mirror[c.key] = .init(version: v, hash: h, json: s)
            } else { m.mirror[c.key] = nil }
        }
        rebuildLocal(&m)
        store.sync = m; store.save(); refreshPhase()
    }

    // MARK: State

    private func handle(_ error: Error) {
        guard let f = IntegrationFailure.from(error) else { refreshPhase(); return }
        if var m = store.sync { m.lastError = f.message; store.sync = m }
        setPhase(.failed(f))
    }

    private func setPhase(_ p: SyncPhase) { phase = p }

    func refreshPhase() {
        guard let m = store.sync, m.enabled else { phase = store.sync?.wipePending == true ? .blocked(.wipePending) : .off; return }
        if !m.conflicts.isEmpty { phase = .blocked(.conflicts(m.conflicts.count)); return }
        phase = m.initialChoiceMade ? .idle : .needsUploadDecision
    }
}
