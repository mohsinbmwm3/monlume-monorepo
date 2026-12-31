import Foundation
import Observation

/// Interactive sign-in, when the build has it. The local mock doesn't need any.
struct SyncSignIn {
    var signIn: () async throws -> Void
    /// A fresh sign-in with exactly these scopes, for wiping, exporting or deleting.
    var stepUp: (_ scopes: [String]) async throws -> Void
    var signOut: () async -> Void
    /// Gives up the step-up session, so ordinary sync goes back to its own sign-in and scopes.
    var endStepUp: () async -> Void = {}
}

/// Orchestrates consent, push, pull, snapshot resync, conflicts and cloud lifecycle against the backend.
///
/// Guarantees (and limits):
///  - Local edits become outbox entries inside `AppStore.save()`, in the same encrypted commit as the edit.
///  - Every mutation keeps one durable UUID for all retries; a push whose answer was lost is simply sent again.
///  - A pulled page is applied to local data and the cursor/mirror advance in ONE `AppStore.save()`; a crash re-pulls the same page.
///  - If a step can't be saved, sync stops there. Nothing is sent whose "sent" mark isn't on disk.
///  - Nothing is uploaded until the user has consented AND chosen to upload existing data, and only from the encrypted vault.
///  - If the server's history restarts (wipe, reset), local data stays and the user decides again. Absence is then never read as deletion.
///  - Stale mutations can never recreate deleted records: the server answers `conflict`, which becomes a user decision.
///  - The client cannot repair server-side limits (non-transactional snapshots, read-then-write statement uniqueness).
@Observable
@MainActor
final class SyncService {
    /// The consent text this app version shows. A newer required version needs an app update.
    static let supportedConsentVersion = 1

    /// Set while something is running or after it failed; otherwise the phase follows from what's stored.
    private var activity: SyncPhase?
    private(set) var isBusy = false

    @ObservationIgnored private let store: AppStore
    @ObservationIgnored private let client: APIClient
    @ObservationIgnored private let auth: SyncSignIn?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let now: () -> Date

    /// The server's records restarted since this device last synced.
    private struct HistoryLost: Error { var epoch: Int }

    init(store: AppStore, client: APIClient, auth: SyncSignIn? = nil, now: @escaping () -> Date = Date.init) {
        self.store = store; self.client = client; self.auth = auth; self.now = now
    }

    var meta: SyncMetadata? { store.sync }
    var canSignIn: Bool { auth != nil }

    var phase: SyncPhase {
        if store.storeFailure != nil { return .blocked(.locked) }
        if let activity { return activity }
        guard let m = store.sync else { return .off }
        if m.withdrawalPending == true { return .blocked(.withdrawalPending) }
        if m.wipePending { return .blocked(.wipePending) }
        guard m.enabled else { return .off }
        guard m.initialChoiceMade else { return .needsUploadDecision }
        return m.conflicts.isEmpty ? .idle : .blocked(.conflicts(m.conflicts.count))
    }

    private func commit(_ m: SyncMetadata?) throws {
        store.sync = m
        guard store.save() else { throw SyncServiceError.notSaved }
    }

    // MARK: Account

    func signIn() async throws {
        guard let auth else { return }
        try await auth.signIn(); activity = nil
    }

    /// Stops using the current account on this device, for example to switch to another. Local records and the cloud copy both stay.
    /// The next account starts from nothing: its own consent, its own upload decision.
    func unlinkAccount() async throws {
        cancel(); activity = nil
        try commit(nil)
        await auth?.signOut()
    }

    /// Who the server says we are, refusing to go on if it isn't the account this device is linked to.
    private func linkedAccount() async throws -> MeDTO {
        let me = try await client.send(Endpoints.me)
        try SupportedSchema.check(me.schemaVersion)
        if let id = store.sync?.accountID, id != me.user.userId { throw SyncServiceError.accountMismatch }
        guard me.user.status == "active" else { throw APIError.forbidden(.accountFrozen) }
        let features = me.capabilities.filter(\.value).keys.sorted()
        if var m = store.sync, m.serverFeatures != features { m.serverFeatures = features; try commit(m) }
        return me
    }

    /// Runs a sensitive request. If the server wants a recent sign-in, signs in once more, re-checks it's the same person, and retries once.
    private func sensitive<T>(scopes: [String], _ work: () async throws -> T) async throws -> T {
        let owner = try await linkedAccount().user.userId
        do { return try await work() }
        catch let e as APIError where e == .forbidden(.reauthRequired) || e == .forbidden(.insufficientScope) {
            guard let auth else { throw e }
            do {
                try await auth.stepUp(["monlume/read"] + scopes)
                // Compared with who it was before, not only with the saved link: the vault may have locked during the sign-in, hiding that.
                guard try await linkedAccount().user.userId == owner else { throw SyncServiceError.accountMismatch }
                let result = try await work()
                await auth.endStepUp()
                return result
            } catch { await auth.endStepUp(); throw error }          // also when somebody else signed in
        }
    }

    // MARK: Consent

    /// Explicit, versioned consent. Enabling does NOT upload anything: the user must still choose what to do with existing data.
    func enableSync(acknowledgingServerReadable: Bool) async throws {
        guard acknowledgingServerReadable else { throw SyncServiceError.consentNotAcknowledged }
        guard !store.isDemo else { throw SyncServiceError.demoData }
        guard store.encryptsAtRest, store.storeFailure == nil else { throw SyncServiceError.vaultRequired }
        cancel()
        let me: MeDTO
        do { me = try await linkedAccount() }
        catch APIError.unauthenticated where auth != nil { try await auth?.signIn(); me = try await linkedAccount() }
        let version = me.sync.requiredConsentVersion ?? Self.supportedConsentVersion
        guard version <= Self.supportedConsentVersion else { throw APIError.consentOutdated }
        let res = try await client.send(try Endpoints.consent(enabled: true, version: version))
        var m = store.sync ?? SyncMetadata()
        if m.epoch != res.sync.epoch || m.isDownloadOnly { m.forgetServerState() }
        m.initialChoiceMade = false; m.initialUploadApproved = false          // turning sync on again always asks again
        m.serverFeatures = me.capabilities.filter(\.value).keys.sorted(); m.accountID = me.user.userId; m.enabled = res.sync.state == "enabled"; m.consentVersion = res.sync.consentVersion
        m.epoch = res.sync.epoch; m.wipePending = res.sync.wipePending; m.withdrawalPending = nil; m.lastError = nil
        activity = nil
        try commit(m)
    }

    /// Withdraws consent. Syncing stops on this device immediately, online or not; the server is told now or, if it can't be reached,
    /// on the next attempt. Local data is untouched; cloud data stays until a wipe.
    func withdrawConsent() async throws {
        cancel()
        guard var m = store.sync else { return }
        m.forgetServerState(); m.enabled = false; m.withdrawalPending = true; m.lastError = nil
        activity = nil
        try commit(m)
        try await finishWithdrawal()
    }

    private func finishWithdrawal() async throws {
        _ = try await linkedAccount()
        _ = try await client.send(try Endpoints.consent(enabled: false, version: store.sync?.consentVersion ?? Self.supportedConsentVersion))
        guard var m = store.sync, m.withdrawalPending == true else { return }
        m.withdrawalPending = nil
        try commit(m)
    }

    /// Bank transactions can be stored by this server. Older ones refuse them.
    var canIncludeBankTransactions: Bool { store.sync?.serverFeatures?.contains("bankTransactions") == true }
    /// A separate yes. Saying no later stops further uploads; ones already in the cloud stay until they or the cloud copy are deleted.
    func includeBankTransactions(_ on: Bool) {
        guard var m = store.sync, m.enabled, !on || canIncludeBankTransactions else { return }
        m.includesBankTransactions = on; store.sync = m; store.save()
    }

    func approveInitialUpload(_ upload: Bool) {
        guard var m = store.sync, m.enabled else { return }
        if upload, m.isDownloadOnly { let epoch = m.epoch; m.forgetServerState(); m.epoch = epoch }
        m.initialUploadApproved = upload; m.initialChoiceMade = true
        activity = nil
        store.sync = m
        store.save()                         // with upload approved, this save also queues the existing local data
    }

    /// Deletes the cloud copies (sync is switched off by the server). Local data is kept. Needs a recent sign-in.
    func wipeCloud() async throws {
        cancel()
        _ = try await sensitive(scopes: ["monlume/write"]) { try await client.send(Endpoints.wipeCloudData) }
        guard var m = store.sync else { return }
        m.forgetServerState(); m.enabled = false; m.wipePending = true; m.lastError = nil
        activity = nil
        try commit(m)
    }

    /// Freezes the account on the server, which then removes its data. Needs a fresh sign-in. Local data is kept.
    func deleteAccount() async throws {
        cancel()
        _ = try await sensitive(scopes: ["monlume/account-delete"]) { try await client.send(Endpoints.deleteAccount) }
        activity = nil
        try commit(nil)
        await auth?.signOut()
    }

    // MARK: Export and reconciliation

    /// Downloads everything the server holds for this account. All pages or nothing: a partial export is never handed over.
    func exportCloudData() async throws -> CloudExport {
        guard store.sync?.accountID != nil else { throw SyncServiceError.notEnabled }
        return try await sensitive(scopes: ["monlume/export"]) {
            let job: ExportJobDTO
            do { job = try await client.send(Endpoints.createExport) }
            catch APIError.rateLimited { throw SyncServiceError.exportLimitReached }     // the server allows three a day
            var records: [ExportRecordDTO] = [], seen = Set<String>(), cursor: String?, last: ExportManifestDTO?
            for _ in 0..<500 {
                let page = try await client.send(try Endpoints.exportPage(id: job.exportId, cursor: cursor))
                guard page.manifest.account.userId == store.sync?.accountID else { throw SyncServiceError.accountMismatch }
                for r in page.records where seen.insert(RecordMapper.key(r.kind, r.recordId)).inserted { records.append(r) }
                last = page.manifest
                guard page.hasMore else { break }
                guard let next = page.nextCursor, next != cursor else { throw SyncServiceError.incompleteExport }
                cursor = next
            }
            guard let manifest = last, manifest.exportId == job.exportId else { throw SyncServiceError.incompleteExport }
            // Pages read live data, so counts may move if something changed meanwhile. If nothing did, they must agree.
            if manifest.currentRevision == manifest.revisionAtCreation, records.count != manifest.recordCount { throw SyncServiceError.incompleteExport }
            return CloudExport(manifest: manifest, records: records)
        }
    }

    /// Has the server check the uploaded statements and compares its answer with this device's own check.
    func reconcileWithCloud(cardID: String? = nil) async throws -> [CloudReconciliation.Row] {
        guard store.sync?.enabled == true else { throw SyncServiceError.notEnabled }
        _ = try await linkedAccount()
        let server = try await client.send(try Endpoints.reconciliation(cardID: cardID))
        let statements = store.data.statements.filter { cardID == nil || $0.cardID == cardID }
        return CloudReconciliation.compare(local: Reconciliation.reconcile(statements), server: server.results)
    }

    // MARK: Running

    func syncNow() {
        guard task == nil, let m = store.sync, m.enabled || m.wipePending || m.withdrawalPending == true else { return }
        guard !store.isDemo else { activity = .blocked(.demoData); return }
        guard store.storeFailure == nil, store.encryptsAtRest else { return }
        generation += 1; let g = generation
        isBusy = true; activity = nil
        task = Task { [weak self] in
            await self?.run(generation: g)
            if let self, self.generation == g { self.task = nil; self.isBusy = false }
        }
    }

    /// Stops in-flight work (account switch, lock, sign-out). Persisted outbox state is untouched.
    func cancel() {
        task?.cancel(); task = nil; generation += 1; isBusy = false
        if case .syncing = activity { activity = nil }
    }

    /// Waits for the current run (for tests and for buttons that need to await).
    func waitUntilIdle() async { if let t = task { await t.value } }

    private func current(_ g: Int) -> Bool { g == generation && !Task.isCancelled }

    private func run(generation g: Int) async {
        do {
            activity = .syncing("Checking your account")
            if store.sync?.withdrawalPending == true {
                try await finishWithdrawal()
                if current(g) { activity = nil }
                return
            }
            let me = try await linkedAccount()
            guard current(g), var m = store.sync else { return }
            guard me.sync.state == "enabled" else {
                // Wiped or switched off, here or on another device.
                if me.sync.wipePending || m.epoch != me.sync.epoch { m.forgetServerState() }
                m.enabled = false; m.wipePending = me.sync.wipePending
                activity = nil
                try commit(m); return
            }
            if let e = m.epoch, e != me.sync.epoch { throw HistoryLost(epoch: me.sync.epoch) }
            guard m.initialChoiceMade else { activity = nil; return }              // nothing moves until the user chooses

            // Capture first so edits made while offline are queued, then push, then pull (pull also detects what push raced with).
            m.epoch = me.sync.epoch; m.wipePending = false
            try commit(m)
            if m.initialUploadApproved { try await push(generation: g) }
            guard current(g) else { return }
            try await pull(generation: g)
            guard current(g), var done = store.sync else { return }
            done.lastSyncAt = now(); done.lastError = nil
            try commit(done)
            activity = nil
        } catch let lost as HistoryLost {
            guard current(g), var m = store.sync else { return }
            m.forgetServerState(); m.epoch = lost.epoch
            m.lastError = "Your cloud copy was reset. Your data on this device is safe. Choose again what to upload."
            activity = nil
            store.sync = m; store.save()
        } catch SyncServiceError.accountMismatch {
            if current(g) { activity = .blocked(.accountMismatch) }
        } catch {
            guard current(g) else { return }
            guard let f = IntegrationFailure.from(error) else { activity = nil; return }
            if var m = store.sync { m.lastError = f.message; store.sync = m }
            activity = .failed(f)
        }
    }

    /// Notices a server whose history restarted: a new epoch, or a revision lower than one already seen.
    private func checkHistory(_ m: inout SyncMetadata, epoch: Int, revision: Int) throws {
        if let e = m.epoch, e != epoch { throw HistoryLost(epoch: epoch) }
        if let r = m.revision, revision < r { throw HistoryLost(epoch: epoch) }
        m.epoch = epoch; m.revision = revision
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
            if !fits(batch + [e]) { break }
            batch.append(e)
        }
        return batch
    }

    private func fits(_ entries: [SyncMetadata.OutboxEntry]) -> Bool {
        guard let dtos = try? entries.map(dto), let body = try? JSONEncoder().encode(PushRequestDTO(mutations: dtos)) else { return false }
        return body.count <= Endpoints.SyncLimits.maxRequestBytes
    }

    private func dto(_ e: SyncMetadata.OutboxEntry) throws -> PushMutationDTO {
        guard let (kind, id) = RecordMapper.split(e.key) else { throw APIError.invalidRequest("key") }
        let data = try e.payload.map { try WireRecord.decode(kind: kind, json: $0) }
        return PushMutationDTO(mutationId: e.id, kind: kind, recordId: id, baseVersion: e.baseVersion, operation: e.operation, data: data)
    }

    private func push(generation g: Int) async throws {
        var contended = 0
        while current(g), var m = store.sync {
            // One record too big for any request must not hold up the rest.
            for i in m.outbox.indices where m.outbox[i].rejectedCode == nil && !fits([m.outbox[i]]) { m.outbox[i].rejectedCode = "TOO_LARGE" }
            let batch = nextBatch(m)
            if batch.isEmpty { try commit(m); return }
            activity = .syncing("Uploading \(m.pendingCount) change\(m.pendingCount == 1 ? "" : "s")")
            // Mark as possibly sent BEFORE the request so a crash mid-flight never re-ids or edits an entry the server may have applied.
            let ids = Set(batch.map(\.id))
            for i in m.outbox.indices where ids.contains(m.outbox[i].id) { m.outbox[i].sentOnce = true; m.outbox[i].attempts += 1 }
            try commit(m)
            let response = try await client.send(try Endpoints.push(try batch.map(dto)))     // on failure the entries stay queued with their ids
            guard current(g) else { return }
            if try apply(response, to: batch) {
                contended += 1
                guard contended < 3 else { throw APIError.server(status: 409, code: "CONTENTION", requestID: nil) }
                try await Task.sleep(nanoseconds: UInt64(contended) * 200_000_000)
            } else { contended = 0 }
        }
    }

    /// Settles a batch. Returns true if the server was too busy with concurrent writes to decide on some of it (those stay queued as they are).
    private func apply(_ response: PushResponseDTO, to batch: [SyncMetadata.OutboxEntry]) throws -> Bool {
        guard var m = store.sync else { return false }
        guard response.results.count == batch.count else { throw APIError.malformedResponse }
        try checkHistory(&m, epoch: response.epoch, revision: response.highWaterRevision)
        var contended = false, stopped = false, acceptedUpsert = false
        for (sent, res) in zip(batch, response.results) {
            guard res.mutationId == nil || res.mutationId == sent.id else { throw APIError.malformedResponse }
            guard let idx = m.outbox.firstIndex(where: { $0.id == sent.id }) else { continue }
            let entry = m.outbox[idx], code = res.error?.code
            switch res.status {
            case .accepted, .duplicate:
                m.outbox.remove(at: idx)
                if entry.operation == .delete { bury(entry.key, &m) }
                else if let v = res.version, let bytes = entry.payload, let h = entry.hash {
                    acceptedUpsert = true
                    if (m.mirror[entry.key]?.version ?? 0) < v { m.mirror[entry.key] = .init(version: v, hash: h, json: bytes) }
                }
            case .conflict where code == "CONTENTION": contended = true
            case .conflict:
                m.outbox.remove(at: idx)
                let live = res.serverRecord.flatMap { $0.deleted ? nil : $0 }
                if entry.operation == .delete && live == nil { bury(entry.key, &m); continue }       // already gone: that's what was wanted
                if let live, let rec = live.data, let mirrored = Self.mirrored(rec, version: live.version) {
                    if entry.operation == .upsert, matchesLocal(rec, key: entry.key, m) { m.mirror[entry.key] = mirrored; continue }   // same content: nothing to decide
                    addConflict(.init(id: entry.id, key: entry.key, code: code ?? "VERSION_CONFLICT", operation: entry.operation, mine: entry.payload,
                                      serverVersion: live.version, server: mirrored.json, serverDeleted: false), &m)
                } else {
                    addConflict(.init(id: entry.id, key: entry.key, code: code ?? "RECORD_DELETED", operation: entry.operation, mine: entry.payload,
                                      serverVersion: nil, server: nil, serverDeleted: true), &m)
                }
            case .invalid:
                switch code {
                case "SYNC_NOT_ENABLED", "ACCOUNT_INACTIVE": stopped = true
                case "NOT_FOUND" where entry.operation == .delete: m.outbox.remove(at: idx); bury(entry.key, &m)
                case "IDEMPOTENCY_KEY_REUSED": m.outbox[idx].id = UUID().uuidString.lowercased(); m.outbox[idx].sentOnce = false
                default: m.outbox[idx].rejectedCode = code ?? "INVALID"
                }
            }
        }
        // Something a refused record pointed at may exist now.
        if acceptedUpsert {
            for i in m.outbox.indices where m.outbox[i].rejectedCode == "REFERENCE_NOT_FOUND" {
                m.outbox[i].rejectedCode = nil; m.outbox[i].sentOnce = false; m.outbox[i].id = UUID().uuidString.lowercased()
            }
        }
        try commit(m)
        if stopped { throw APIError.forbidden(.syncNotEnabled) }
        return contended
    }

    private func bury(_ key: String, _ m: inout SyncMetadata) {
        m.mirror[key] = nil; m.remoteOnly[key] = nil
        if !m.tombstones.contains(key) { m.tombstones.append(key) }
    }
    private func addConflict(_ c: SyncMetadata.Conflict, _ m: inout SyncMetadata) {
        m.conflicts.removeAll { $0.key == c.key }
        m.conflicts.append(c)
    }
    private static func mirrored(_ rec: WireRecord, version: Int) -> SyncMetadata.Mirrored? {
        guard let bytes = try? RecordMapper.canonicalBytes(rec), let h = RecordMapper.hash(rec) else { return nil }
        return .init(version: version, hash: h, json: bytes)
    }
    /// Whether this device's current value, plus the fields only the server has, is what the server holds.
    private func matchesLocal(_ server: WireRecord, key: String, _ m: SyncMetadata) -> Bool {
        var prior = SyncCapture.priorRecords(m); prior[key] = server
        guard let mine = RecordMapper.toWire(store.data, prior: prior, tombstones: Set(m.tombstones), now: now(), options: m.wireOptions).records[key] else { return false }
        return RecordMapper.hash(mine) == RecordMapper.hash(server)
    }

    // MARK: Pull and snapshot

    private func pull(generation g: Int) async throws {
        if store.sync?.cursor == nil { try await snapshotResync(generation: g) }
        while current(g), let cursor = store.sync?.cursor {
            activity = .syncing("Downloading changes")
            let page: PullResponseDTO
            do { page = try await client.send(Endpoints.pull(cursor: cursor)) }
            catch APIError.resyncRequired {
                guard current(g) else { return }
                try await snapshotResync(generation: g); continue
            }
            guard current(g) else { return }
            try applyPulled(page)
            if !page.hasMore { return }
            guard page.nextCursor != cursor else { throw APIError.malformedResponse }
        }
    }

    /// Applies a page to the mirror and local data, and advances the cursor, in one commit.
    private func applyPulled(_ page: PullResponseDTO) throws {
        guard var m = store.sync else { return }
        let before = m
        try checkHistory(&m, epoch: page.epoch, revision: page.highWaterRevision)
        for c in page.changes {
            try SupportedSchema.check(c.schemaVersion)
            let key = RecordMapper.key(c.kind, c.recordId)
            if let have = m.mirror[key], have.version >= c.version { continue }       // our own write, or an older replay
            switch c.operation {
            case .upsert:
                if m.tombstones.contains(key) { continue }                            // deleted since; ids are never reused
                guard let rec = c.data, let mirrored = Self.mirrored(rec, version: c.version) else { throw APIError.malformedResponse }
                m.mirror[key] = mirrored
            case .delete:
                bury(key, &m)
                gone(key, &m)
            }
        }
        m.cursor = page.nextCursor
        rebuildLocal(&m, before: before)
        try commit(m)
    }

    /// The server no longer has this record. A queued edit to it needs a decision; a queued deletion is simply done.
    private func gone(_ key: String, _ m: inout SyncMetadata) {
        for e in m.outbox where e.key == key {
            if e.operation == .upsert {
                addConflict(.init(id: e.id, key: key, code: "RECORD_DELETED", operation: .upsert, mine: e.payload, serverVersion: nil, server: nil, serverDeleted: true), &m)
            }
        }
        m.outbox.removeAll { $0.key == key }
    }

    /// Reads the whole cloud copy and replaces the mirror with it, in one commit. Pulling then continues from its resume cursor, which
    /// also delivers anything written while the pages were being read.
    private func snapshotResync(generation g: Int) async throws {
        activity = .syncing("Refreshing from the cloud")
        var mirror: [String: SyncMetadata.Mirrored] = [:], cursor: String?, last: SnapshotPageDTO?
        for _ in 0..<500 {
            let p = try await client.send(Endpoints.snapshot(cursor: cursor))
            guard current(g) else { return }
            if let l = last, l.epoch != p.epoch { throw HistoryLost(epoch: p.epoch) }
            for r in p.records {
                try SupportedSchema.check(r.schemaVersion)
                guard let mirrored = Self.mirrored(r.data, version: r.version) else { throw APIError.malformedResponse }
                mirror[RecordMapper.key(r.kind, r.recordId)] = mirrored
            }
            last = p
            guard p.hasMore else { break }
            guard let next = p.nextCursor, next != cursor else { throw APIError.malformedResponse }
            cursor = next
        }
        // Only a complete snapshot carries a resume cursor. Anything less must not be mistaken for the whole picture.
        guard let end = last, !end.hasMore, let resume = end.resumeCursor else { throw APIError.malformedResponse }
        guard var m = store.sync else { return }
        let before = m
        try checkHistory(&m, epoch: end.epoch, revision: end.snapshotRevision)
        for key in before.mirror.keys.sorted() where mirror[key] == nil { bury(key, &m); gone(key, &m) }     // deleted elsewhere since the last sync
        m.tombstones.removeAll { mirror[$0] != nil }
        m.mirror = mirror; m.cursor = resume
        rebuildLocal(&m, before: before)
        try commit(m)
    }

    /// Server mirror overlaid with local pending changes becomes the app's data. `before` is the state the current local data was built on;
    /// `dropping` is a record the user agreed to remove here.
    private func rebuildLocal(_ m: inout SyncMetadata, before: SyncMetadata, dropping: String? = nil) {
        var recs = SyncCapture.priorRecords(m)
        let mapped = RecordMapper.toWire(store.data, prior: SyncCapture.priorRecords(before), tombstones: Set(before.tombstones), now: now(), options: before.wireOptions), local = mapped.records
        // Only on this device so far. That includes one entered again under an id the cloud has retired: it can't sync, but it isn't lost.
        for (k, r) in local where recs[k] == nil && before.mirror[k] == nil && k != dropping { recs[k] = r }
        // Figures from Gmail are never queued, so an unchanged cloud copy must not undo them. One changed elsewhere since is newer and wins.
        for k in mapped.held where k != dropping && m.mirror[k] != nil && m.mirror[k]?.hash == before.mirror[k]?.hash { recs[k] = local[k] }
        if m.initialUploadApproved {
            for e in m.outbox { recs[e.key] = e.operation == .delete ? nil : local[e.key] ?? recs[e.key] }
        } else {
            // Download only: this device's own edits aren't queued anywhere, so they must be kept here.
            for (k, r) in local where recs[k] != nil {
                if let old = before.mirror[k], old.hash == RecordMapper.hash(r) { continue }
                recs[k] = r
            }
            for k in before.mirror.keys where local[k] == nil && before.remoteOnly[k] == nil { recs[k] = nil }
        }
        for c in m.conflicts { recs[c.key] = c.operation == .delete ? nil : local[c.key] ?? recs[c.key] }
        var data = store.data
        let deleted = Set(before.mirror.keys).union(m.tombstones).union([dropping].compactMap { $0 }).subtracting(recs.keys)
        let remote = RecordMapper.apply(recs, deleted: deleted, to: &data)
        m.remoteOnly = [:]
        for k in remote { if let b = m.mirror[k]?.json { m.remoteOnly[k] = b } }
        store.data = data
    }

    // MARK: Conflicts

    enum Resolution { case keepMine, keepServer }

    /// User-directed resolution.
    ///  - Keep mine: the server's current version becomes the base and the local value is queued on top of it as a new mutation. If the
    ///    cloud copy was deleted, the local record gets a new id (everything that refers to it follows) and is created again.
    ///  - Keep the cloud version: the local value is replaced, or removed if the cloud copy was deleted.
    func resolve(_ conflictID: String, _ choice: Resolution) {
        guard var m = store.sync, let i = m.conflicts.firstIndex(where: { $0.id == conflictID }) else { return }
        let c = m.conflicts[i]
        if choice == .keepMine, !c.canKeepMine { return }
        m.conflicts.remove(at: i)
        let before = m
        if c.serverDeleted {
            bury(c.key, &m)
            if choice == .keepMine, c.operation == .upsert, let (kind, id) = RecordMapper.split(c.key) {
                var data = store.data
                let mint = { UUID().uuidString.lowercased() }
                if data.renameRecord(kind, from: id, to: mint(), mint: mint) { store.data = data }
            } else { rebuildLocal(&m, before: before, dropping: c.key) }
        } else if let v = c.serverVersion, let json = c.server, let (kind, _) = RecordMapper.split(c.key),
                  let rec = try? WireRecord.decode(kind: kind, json: json), let mirrored = Self.mirrored(rec, version: v) {
            m.mirror[c.key] = mirrored
            if choice == .keepServer { rebuildLocal(&m, before: before) }
        }
        activity = nil
        store.sync = m
        store.save()                         // capture queues whatever still differs from the server
    }
}
