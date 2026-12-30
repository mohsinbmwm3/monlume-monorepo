import Foundation

/// Turns local edits into durable outbox entries. Pure and synchronous: `AppStore.save()` calls it so the data change and its
/// outbox entry are written in one commit. It never touches the network.
enum SyncCapture {
    static func hash(_ rec: WireRecord) -> String? {
        (try? RecordMapper.canonicalBytes(rec)).map { Hashing.sha256Hex($0) }
    }

    /// Decodes the mirror's last server payloads (used to carry over fields iOS doesn't own).
    static func priorRecords(_ meta: SyncMetadata) -> [String: WireRecord] {
        var out: [String: WireRecord] = [:]
        for (k, m) in meta.mirror { if let (kind, _) = RecordMapper.split(k), let r = try? WireRecord.decode(kind: kind, json: m.json) { out[k] = r } }
        for (k, d) in meta.remoteOnly { if let (kind, _) = RecordMapper.split(k), let r = try? WireRecord.decode(kind: kind, json: d) { out[k] = r } }
        return out
    }

    /// Compares what the app holds now with what the server last had, and queues the difference. Idempotent: running it twice
    /// without further edits queues nothing new.
    static func capture(data: FinanceData, meta: inout SyncMetadata, now: Date = Date(), mintID: () -> String = { UUID().uuidString.lowercased() }) {
        guard meta.enabled, meta.initialUploadApproved, meta.wipePending == false else { return }
        let prior = priorRecords(meta)
        let out = RecordMapper.toWire(data, prior: prior, now: now)
        meta.unsyncable = out.unsyncable.sorted()
        let conflicted = Set(meta.conflicts.map(\.key))
        let tomb = Set(meta.tombstones)

        func queued(_ key: String) -> Int? { meta.outbox.lastIndex { $0.key == key && $0.rejectedCode == nil } }

        for (key, rec) in out.records.sorted(by: { $0.key < $1.key }) {
            guard let h = hash(rec), let bytes = try? RecordMapper.canonicalBytes(rec, includeAsOf: true) else { continue }
            if conflicted.contains(key) { continue }                       // the user must resolve it first
            let mirrored = meta.mirror[key]
            if mirrored?.hash == h, queued(key) == nil { continue }          // unchanged since the server's copy
            if let i = queued(key) {
                if meta.outbox[i].hash == h { continue }                     // already queued exactly this
                if !meta.outbox[i].sentOnce {                                // never sent: coalesce into the same entry
                    meta.outbox[i].payload = bytes; meta.outbox[i].hash = h; continue
                }
                continue                                                     // in flight: the next capture after it settles will queue the delta
            }
            if tomb.contains(key) { meta.unsyncable.append(key); continue }  // a deleted id is never reused: mint a new id
            if let (kind, _) = RecordMapper.split(key), kind.isInsertOnly, mirrored != nil { continue }   // source data can't be edited
            meta.outbox.append(.init(id: mintID(), key: key, operation: .upsert, baseVersion: mirrored?.version ?? 0, payload: bytes, hash: h, createdAt: now))
        }

        // Local deletions: a mirrored record that no longer exists locally (and isn't one iOS keeps remote-only).
        for (key, m) in meta.mirror where out.records[key] == nil && meta.remoteOnly[key] == nil {
            guard !conflicted.contains(key), let (kind, id) = RecordMapper.split(key) else { continue }
            if isDerived(kind, id: id, records: out.records) { continue }     // e.g. a snapshot whose owner still exists
            if let i = queued(key) {
                if meta.outbox[i].operation == .delete { continue }
                if !meta.outbox[i].sentOnce { meta.outbox.remove(at: i) } else { continue }
            }
            meta.outbox.append(.init(id: mintID(), key: key, operation: .delete, baseVersion: m.version, payload: nil, hash: nil, createdAt: now))
        }
        // A create queued for a record that was then deleted before ever being sent simply disappears.
        meta.outbox.removeAll { e in e.operation == .upsert && e.baseVersion == 0 && !e.sentOnce && out.records[e.key] == nil }
    }

    /// Snapshot-type records are written alongside their owner; they aren't deleted just because the app regenerated them.
    private static func isDerived(_ kind: RecordKind, id: String, records: [String: WireRecord]) -> Bool {
        switch kind {
        case .cardSnapshot where id.hasPrefix("snap-"): return records[RecordMapper.key(.creditCard, String(id.dropFirst(5)))] != nil
        case .valuationSnapshot where id.hasPrefix("val-"): return records[RecordMapper.key(.investmentHolding, String(id.dropFirst(4)))] != nil
        default: return false
        }
    }
}
