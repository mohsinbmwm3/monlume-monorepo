import Foundation

/// Turns local edits into durable outbox entries. Pure and synchronous: `AppStore.save()` calls it so the data change and its
/// outbox entry are written in one commit. It never touches the network.
enum SyncCapture {
    /// As canonical JSON writes it. Quotes inside text are escaped, so no title can match.
    private static let demoMark = Data(#""provenance":"demo""#.utf8)

    /// Decodes the mirror's last server payloads (used to carry over fields iOS doesn't own).
    static func priorRecords(_ meta: SyncMetadata) -> [String: WireRecord] {
        var out: [String: WireRecord] = [:]
        for (k, m) in meta.mirror { if let (kind, _) = RecordMapper.split(k), let r = try? WireRecord.decode(kind: kind, json: m.json) { out[k] = r } }
        return out
    }

    /// Compares what the app holds now with what the server last had, and queues the difference. Idempotent: running it twice
    /// without further edits queues nothing new.
    static func capture(data: FinanceData, meta: inout SyncMetadata, now: Date = Date(), mintID: () -> String = { UUID().uuidString.lowercased() }) {
        guard meta.enabled, meta.initialUploadApproved, meta.wipePending == false else { return }
        let prior = priorRecords(meta)
        let tomb = Set(meta.tombstones)
        var out = RecordMapper.toWire(data, prior: prior, tombstones: tomb, now: now, options: meta.wireOptions)
        out.records = out.uploadable(prior: prior)
        meta.heldFromGmail = out.held.isEmpty ? nil : out.held.count
        var unsyncable = Set(out.unsyncable)
        let conflicted = Set(meta.conflicts.map(\.key))

        func queued(_ key: String) -> Int? { meta.outbox.lastIndex { $0.key == key && $0.rejectedCode == nil } }
        func rejected(_ key: String) -> Int? { meta.outbox.lastIndex { $0.key == key && $0.rejectedCode != nil } }

        for (key, rec) in out.records.sorted(by: { $0.key < $1.key }) {
            guard let h = RecordMapper.hash(rec), let bytes = try? RecordMapper.canonicalBytes(rec) else { unsyncable.insert(key); continue }   // e.g. amount out of range
            if bytes.range(of: Self.demoMark) != nil { unsyncable.insert(key); continue }       // fictional, even if it ended up among real records
            if conflicted.contains(key) { continue }                         // the user must resolve it first
            if let i = rejected(key) {
                if meta.outbox[i].hash == h { continue }                     // the server refused exactly this; resending can't help
                meta.outbox.remove(at: i)                                    // edited since: the new content gets its own mutation
            }
            let mirrored = meta.mirror[key]
            if let i = queued(key) {
                if meta.outbox[i].sentOnce || meta.outbox[i].hash == h { continue }   // in flight (the delta is queued once it settles), or already queued
                if mirrored?.hash == h { meta.outbox.remove(at: i); continue }        // edited back to what the server has
                meta.outbox[i].operation = .upsert; meta.outbox[i].payload = bytes; meta.outbox[i].hash = h   // never sent: coalesce
                continue
            }
            if mirrored?.hash == h { continue }                              // unchanged since the server's copy
            if tomb.contains(key) { unsyncable.insert(key); continue }       // a deleted id is never reused
            if let (kind, _) = RecordMapper.split(key), kind.isInsertOnly, mirrored != nil { continue }   // source data can't be edited
            meta.outbox.append(.init(id: mintID(), key: key, operation: .upsert, baseVersion: mirrored?.version ?? 0, payload: bytes, hash: h, createdAt: now))
        }

        // Local deletions: a mirrored record the app models that no longer exists locally. Records iOS only preserves are never deleted,
        // except the history of a card or holding the user deleted.
        for (key, m) in meta.mirror.sorted(by: { $0.key < $1.key }) where out.records[key] == nil {
            guard !conflicted.contains(key), rejected(key) == nil else { continue }
            if meta.remoteOnly[key] != nil, !ownerWasDeleted(prior[key], meta: meta, local: out.records) { continue }
            if let i = queued(key) {
                if meta.outbox[i].operation == .delete || meta.outbox[i].sentOnce { continue }
                meta.outbox.remove(at: i)
            }
            meta.outbox.append(.init(id: mintID(), key: key, operation: .delete, baseVersion: m.version, payload: nil, hash: nil, createdAt: now))
        }
        // A create that never left this device simply disappears when its record does.
        meta.outbox.removeAll { e in e.operation == .upsert && out.records[e.key] == nil && (e.rejectedCode != nil || (e.baseVersion == 0 && !e.sentOnce)) }
        meta.unsyncable = unsyncable.sorted()
    }

    private static func ownerWasDeleted(_ rec: WireRecord?, meta: SyncMetadata, local: [String: WireRecord]) -> Bool {
        let owner: String
        switch rec {
        case .cardSnapshot(let s)?: owner = RecordMapper.key(.creditCard, s.cardId)
        case .valuationSnapshot(let v)?: owner = RecordMapper.key(.investmentHolding, v.holdingId)
        default: return false
        }
        return meta.mirror[owner] != nil && meta.remoteOnly[owner] == nil && local[owner] == nil
    }
}
