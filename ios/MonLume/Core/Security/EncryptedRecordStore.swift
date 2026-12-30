import Foundation
import CryptoKit

struct RecordPayload: Equatable {
    var kind: String
    var id: String
    var schema: UInt16 = 1
    var data: Data
}

enum RecordStoreError: Error, Equatable {
    case locked                 // no key in memory
    case keyUnavailable(UInt32) // a record needs a key version that isn't loaded
    case corrupt                // manifest/record missing, tampered, mismatched or undecodable
    case io                     // file system failure
    case injectedFailure        // test hook
}

/// Encrypted, crash-safe record store.
///
/// Layout in `files.directory`:
///  - `manifest.mlrec`: sealed list of (kind, id, revision, keyVersion, SHA-256 of payload). Written LAST, atomically.
///  - `<hash>.<revision>.mlrec`: one sealed envelope per record revision. Never modified once written.
///
/// A commit writes new revision files, then the manifest, then removes superseded files. A crash at any point leaves
/// the previous manifest and every file it references intact, so the previous state still loads. Files not referenced
/// by the manifest (from an interrupted commit) are ignored and cleaned up by the next commit.
/// Load fails closed: any missing, tampered, mismatched or undecodable record fails the whole load. Nothing is
/// regenerated, patched or reset.
final class EncryptedRecordStore {
    struct Entry: Codable, Equatable {
        var kind: String, id: String
        var revision: UInt64
        var keyVersion: UInt32
        var schema: UInt16
        var digest: String
    }
    private struct Manifest: Codable { var entries: [Entry] }

    static let manifestName = "manifest.mlrec"

    let files: ProtectedFileStore
    let vaultID: String
    private let crypto: VaultCrypto
    private let keyring: VaultKeyring
    private var known: [String: Entry] = [:]      // "kind|id" → last committed entry
    private var knownLoaded = false

    /// Test hook: throw after this many record-file writes within one commit (simulates a crash).
    var failAfterRecordWrites: Int?
    /// Test hook: throw instead of writing the manifest (simulates a crash after records, before the commit point).
    var failBeforeManifest = false

    init(files: ProtectedFileStore, vaultID: String, crypto: VaultCrypto = AESGCMVaultCrypto(), keyring: VaultKeyring) {
        self.files = files; self.vaultID = vaultID; self.crypto = crypto; self.keyring = keyring
    }

    /// True when the store has a manifest or any record file, so a missing manifest is never mistaken for an empty store.
    var hasData: Bool {
        files.exists(Self.manifestName) || ((try? files.list()) ?? []).contains { $0.hasSuffix(".mlrec") }
    }

    private func fileName(_ e: Entry) -> String { "\(Hashing.sha256Hex("\(e.kind)|\(e.id)").prefix(24)).\(e.revision).mlrec" }
    private func slot(_ kind: String, _ id: String) -> String { "\(kind)|\(id)" }

    // MARK: Load

    func loadAll() throws -> [RecordPayload] {
        guard keyring.isUnlocked else { throw RecordStoreError.locked }
        guard let manifestBytes = try readIO(Self.manifestName) else {
            // Record files without a manifest mean data exists but its index is gone. That's corruption, not "empty".
            if let names = try? files.list(), names.contains(where: { $0.hasSuffix(".mlrec") }) { throw RecordStoreError.corrupt }
            known = [:]; knownLoaded = true; return []
        }
        let manifest = try decodeManifest(manifestBytes)
        var out: [RecordPayload] = []
        var map: [String: Entry] = [:]
        for e in manifest.entries {
            guard let bytes = try readIO(fileName(e)) else { throw RecordStoreError.corrupt }
            let (header, plain) = try open(bytes)
            guard header.kind == e.kind, header.recordID == e.id, header.revision == e.revision,
                  header.keyVersion == e.keyVersion, Hashing.sha256Hex(plain) == e.digest else { throw RecordStoreError.corrupt }
            out.append(RecordPayload(kind: e.kind, id: e.id, schema: header.schemaVersion, data: plain))
            map[slot(e.kind, e.id)] = e
        }
        if let m = known["manifest|manifest"] { map["manifest|manifest"] = m }   // keep manifest revision monotonic
        known = map; knownLoaded = true
        return out
    }

    // MARK: Commit

    /// Replaces the stored state with `records`. Unchanged records are not re-encrypted.
    func commit(_ records: [RecordPayload]) throws {
        guard let current = keyring.current else { throw RecordStoreError.locked }
        if !knownLoaded { _ = try loadAll() }
        var entries: [Entry] = []
        var newMap: [String: Entry] = [:]
        var written = 0
        for r in records {
            let key = slot(r.kind, r.id)
            let digest = Hashing.sha256Hex(r.data)
            if let prior = known[key], prior.digest == digest, prior.keyVersion == current.version, prior.schema == r.schema {
                entries.append(prior); newMap[key] = prior; continue
            }
            let entry = Entry(kind: r.kind, id: r.id, revision: (known[key]?.revision ?? 0) + 1,
                              keyVersion: current.version, schema: r.schema, digest: digest)
            if let limit = failAfterRecordWrites, written >= limit { throw RecordStoreError.injectedFailure }
            let header = VaultRecordHeader(keyVersion: entry.keyVersion, schemaVersion: entry.schema, revision: entry.revision,
                                           kind: entry.kind, recordID: entry.id)
            try writeIO(try seal(r.data, header: header, key: current.key), fileName(entry))
            written += 1
            entries.append(entry); newMap[key] = entry
        }
        if failBeforeManifest { throw RecordStoreError.injectedFailure }
        let mHeader = VaultRecordHeader(keyVersion: current.version, schemaVersion: 1,
                                        revision: (known["manifest|manifest"]?.revision ?? 0) + 1,
                                        kind: "manifest", recordID: "manifest")
        let manifestData = try JSONEncoder().encode(Manifest(entries: entries))
        try writeIO(try seal(manifestData, header: mHeader, key: current.key), Self.manifestName)    // commit point
        known = newMap
        known["manifest|manifest"] = Entry(kind: "manifest", id: "manifest", revision: mHeader.revision, keyVersion: current.version, schema: 1, digest: "")
        cleanup(keeping: Set(entries.map(fileName)))
    }

    /// Removes every record and forgets what was committed. Forgetting matters: a later commit of identical content must write its
    /// file again instead of referring to one that no longer exists.
    func wipe() throws {
        known = [:]; knownLoaded = false
        do { for n in try files.list() where n.hasSuffix(".mlrec") { try files.remove(n) } } catch { throw RecordStoreError.io }
    }

    /// Re-seals up to `limit` records that use an older key version. Returns how many remain. Resumable: each call
    /// commits its own consistent manifest, so an interruption between calls loses nothing.
    func reencryptOldKeys(limit: Int) throws -> Int {
        guard let current = keyring.current else { throw RecordStoreError.locked }
        let all = try loadAll()
        let stale = all.filter { known[slot($0.kind, $0.id)]?.keyVersion != current.version }
        guard !stale.isEmpty else { return 0 }
        let batch = Set(stale.prefix(limit).map { slot($0.kind, $0.id) })
        var rewrite: [Entry] = []
        for r in all where batch.contains(slot(r.kind, r.id)) {
            var e = known[slot(r.kind, r.id)]!
            e.revision += 1; e.keyVersion = current.version
            let header = VaultRecordHeader(keyVersion: e.keyVersion, schemaVersion: e.schema, revision: e.revision, kind: e.kind, recordID: e.id)
            try writeIO(try seal(r.data, header: header, key: current.key), fileName(e))
            rewrite.append(e)
        }
        var entries = all.compactMap { known[slot($0.kind, $0.id)] }.map { old in rewrite.first { $0.kind == old.kind && $0.id == old.id } ?? old }
        entries.sort { ($0.kind, $0.id) < ($1.kind, $1.id) }
        let mHeader = VaultRecordHeader(keyVersion: current.version, schemaVersion: 1,
                                        revision: (known["manifest|manifest"]?.revision ?? 0) + 1, kind: "manifest", recordID: "manifest")
        try writeIO(try seal(try JSONEncoder().encode(Manifest(entries: entries)), header: mHeader, key: current.key), Self.manifestName)
        for e in entries { known[slot(e.kind, e.id)] = e }
        known["manifest|manifest"] = Entry(kind: "manifest", id: "manifest", revision: mHeader.revision, keyVersion: current.version, schema: 1, digest: "")
        cleanup(keeping: Set(entries.map(fileName)))
        return stale.count - batch.count
    }

    /// Key versions still referenced by committed records. Retire an old key only when this no longer contains it.
    func keyVersionsInUse() throws -> Set<UInt32> {
        _ = try loadAll()
        return Set(known.filter { $0.key != "manifest|manifest" }.map(\.value.keyVersion))
    }

    // MARK: Helpers

    private func seal(_ data: Data, header: VaultRecordHeader, key: SymmetricKey) throws -> Data {
        do { return try crypto.seal(data, header: header, vaultID: vaultID, key: key) }
        catch { throw RecordStoreError.corrupt }
    }

    private func open(_ bytes: Data) throws -> (VaultRecordHeader, Data) {
        guard let header = try? crypto.peekHeader(bytes) else { throw RecordStoreError.corrupt }
        guard let key = keyring.key(version: header.keyVersion) else { throw RecordStoreError.keyUnavailable(header.keyVersion) }
        do { let r = try crypto.open(bytes, vaultID: vaultID, key: key); return (r.header, r.plaintext) }
        catch { throw RecordStoreError.corrupt }
    }

    private func decodeManifest(_ bytes: Data) throws -> Manifest {
        let (header, plain) = try open(bytes)
        guard header.kind == "manifest", header.recordID == "manifest",
              let m = try? JSONDecoder().decode(Manifest.self, from: plain) else { throw RecordStoreError.corrupt }
        known["manifest|manifest"] = Entry(kind: "manifest", id: "manifest", revision: header.revision, keyVersion: header.keyVersion, schema: 1, digest: "")
        return m
    }

    private func readIO(_ name: String) throws -> Data? {
        do { return try files.read(name) } catch { throw RecordStoreError.io }
    }
    private func writeIO(_ data: Data, _ name: String) throws {
        do { try files.write(data, name: name) } catch { throw RecordStoreError.io }
    }
    private func cleanup(keeping: Set<String>) {
        guard let names = try? files.list() else { return }
        for n in names where n.hasSuffix(".mlrec") && n != Self.manifestName && !keeping.contains(n) { try? files.remove(n) }
    }
}
