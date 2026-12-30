import type { RecordKind } from '../sync/schemas.js';
import {
  ContentionError, IdempotencyExistsError, QuotaExceededError, VersionConflictError,
  type ChangeEvent, type CommitInput, type ExportJob, type IdempotencyItem, type MutationResultRecord, type PurgeJob,
  type RateLimiter, type Repository, type StoredRecord, type SyncState, type TenantMeta,
} from './types.js';

interface Tenant {
  meta: TenantMeta;
  records: Map<string, StoredRecord>;
  changes: ChangeEvent[];
  idempotency: Map<string, IdempotencyItem>;
  exports: Map<string, ExportJob>;
}

const key = (kind: RecordKind, id: string) => `${kind}#${id}`;
const clone = <T>(v: T): T => structuredClone(v);

/** In-memory fake with the same atomic/conditional semantics as the DynamoDB repository. */
export class InMemoryRepository implements Repository {
  protected tenants = new Map<string, Tenant>();
  /** Test hook: make purge steps fail to exercise retry handling. */
  failPurgeWith: Error | null = null;

  getMeta(subject: string): Promise<TenantMeta | null> {
    const t = this.tenants.get(subject);
    return Promise.resolve(t ? clone(t.meta) : null);
  }

  createMeta(subject: string, now: string): Promise<TenantMeta> {
    let t = this.tenants.get(subject);
    if (!t) {
      t = {
        meta: { status: 'active', revision: 0, epoch: 1, recordCount: 0, minRetainedRevision: 0, syncState: 'not_enrolled', consentVersion: null, consentUpdatedAt: null, purge: null, createdAt: now, updatedAt: now },
        records: new Map(), changes: [], idempotency: new Map(), exports: new Map(),
      };
      this.tenants.set(subject, t);
    }
    return Promise.resolve(clone(t.meta));
  }

  setConsent(subject: string, state: SyncState, consentVersion: number, now: string): Promise<void> {
    const t = this.tenants.get(subject);
    if (t && t.meta.status === 'active') {
      t.meta.syncState = state;
      t.meta.consentVersion = consentVersion;
      t.meta.consentUpdatedAt = now;
      t.meta.updatedAt = now;
    }
    return Promise.resolve();
  }

  getRecord(subject: string, kind: RecordKind, recordId: string): Promise<StoredRecord | null> {
    const r = this.tenants.get(subject)?.records.get(key(kind, recordId));
    return Promise.resolve(r ? clone(r) : null);
  }

  getIdempotency(subject: string, mutationId: string): Promise<IdempotencyItem | null> {
    const i = this.tenants.get(subject)?.idempotency.get(mutationId);
    return Promise.resolve(i ? clone(i) : null);
  }

  commit(subject: string, input: CommitInput): Promise<MutationResultRecord> {
    const t = this.tenants.get(subject);
    // Evaluate every condition before applying any write (all-or-nothing).
    if (!t || t.meta.status !== 'active' || t.meta.syncState !== 'enabled') return Promise.reject(new VersionConflictError('tenant inactive'));
    if (t.idempotency.has(input.mutationId)) return Promise.reject(new IdempotencyExistsError());
    const existing = t.records.get(key(input.record.kind, input.record.recordId));
    if ((existing?.version ?? 0) !== input.expectedVersion) return Promise.reject(new VersionConflictError());
    if (t.meta.revision !== input.expectedRevision || t.meta.epoch !== input.expectedEpoch) return Promise.reject(new ContentionError());
    if (input.recordCountDelta > 0 && t.meta.recordCount + input.recordCountDelta > input.maxRecords) return Promise.reject(new QuotaExceededError());

    const revision = t.meta.revision + 1;
    const stored: StoredRecord = { ...clone(input.record), revision };
    t.records.set(key(stored.kind, stored.recordId), stored);
    t.meta.revision = revision;
    t.meta.recordCount += input.recordCountDelta;
    t.meta.updatedAt = input.now;
    t.changes.push({ revision, kind: stored.kind, recordId: stored.recordId, version: stored.version, schemaVersion: stored.schemaVersion, operation: stored.deleted ? 'delete' : 'upsert', data: clone(stored.data), updatedAt: stored.updatedAt });
    const result: MutationResultRecord = { status: 'accepted', mutationId: input.mutationId, kind: stored.kind, recordId: stored.recordId, version: stored.version, revision };
    t.idempotency.set(input.mutationId, { mutationId: input.mutationId, requestHash: input.requestHash, result, createdAt: input.now });
    return Promise.resolve(clone(result));
  }

  queryChanges(subject: string, after: number, limit: number): Promise<ChangeEvent[]> {
    const t = this.tenants.get(subject);
    return Promise.resolve(t ? clone(t.changes.filter((c) => c.revision > after).slice(0, limit)) : []);
  }

  listRecords(subject: string): Promise<StoredRecord[]> {
    const t = this.tenants.get(subject);
    return Promise.resolve(t ? clone([...t.records.values()]) : []);
  }

  listRecordsOfKind(subject: string, kind: RecordKind): Promise<StoredRecord[]> {
    const t = this.tenants.get(subject);
    return Promise.resolve(t ? clone([...t.records.values()].filter((r) => r.kind === kind)) : []);
  }

  listRecordsPage(subject: string, after: string | null, limit: number): Promise<{ records: StoredRecord[]; lastKey: string | null }> {
    const t = this.tenants.get(subject);
    if (!t) return Promise.resolve({ records: [], lastKey: null });
    const keys = [...t.records.keys()].sort().filter((k) => after === null || k > after);
    const page = keys.slice(0, limit);
    return Promise.resolve({ records: clone(page.map((k) => t.records.get(k)!)), lastKey: keys.length > limit ? page[page.length - 1]! : null });
  }

  scheduleAccountDeletion(subject: string, now: string): Promise<void> {
    const t = this.tenants.get(subject);
    if (t && t.meta.status === 'active') {
      t.meta.status = 'deletion_pending';
      t.meta.purge = { kind: 'account', attempts: 0, nextAttemptAt: now, failed: false, requestedAt: now };
      t.meta.updatedAt = now;
    }
    return Promise.resolve();
  }

  scheduleCloudWipe(subject: string, now: string): Promise<void> {
    const t = this.tenants.get(subject);
    if (t && t.meta.status === 'active' && t.meta.purge === null) {
      t.meta.syncState = 'disabled';
      t.meta.purge = { kind: 'cloudData', attempts: 0, nextAttemptAt: now, failed: false, requestedAt: now };
      t.meta.updatedAt = now;
    }
    return Promise.resolve();
  }

  listDuePurges(now: string, limit: number): Promise<string[]> {
    const due = [...this.tenants.entries()]
      .filter(([, t]) => t.meta.purge !== null && !t.meta.purge.failed && t.meta.purge.nextAttemptAt <= now)
      .sort(([, a], [, b]) => (a.meta.purge!.nextAttemptAt < b.meta.purge!.nextAttemptAt ? -1 : 1))
      .slice(0, limit)
      .map(([s]) => s);
    return Promise.resolve(due);
  }

  recordPurgeAttempt(subject: string, job: Pick<PurgeJob, 'attempts' | 'nextAttemptAt' | 'failed' | 'lastErrorClass'>, now: string): Promise<void> {
    const t = this.tenants.get(subject);
    if (t?.meta.purge) {
      t.meta.purge = { ...t.meta.purge, ...job };
      t.meta.updatedAt = now;
    }
    return Promise.resolve();
  }

  purgeAccount(subject: string, now: string): Promise<void> {
    if (this.failPurgeWith) return Promise.reject(this.failPurgeWith);
    const t = this.tenants.get(subject);
    if (t) {
      t.records.clear(); t.changes = []; t.idempotency.clear(); t.exports.clear();
      t.meta = { ...t.meta, status: 'deleted', revision: 0, recordCount: 0, minRetainedRevision: 0, syncState: 'disabled', purge: null, updatedAt: now };
    }
    return Promise.resolve();
  }

  wipeCloudData(subject: string, now: string): Promise<void> {
    if (this.failPurgeWith) return Promise.reject(this.failPurgeWith);
    const t = this.tenants.get(subject);
    if (t) {
      t.records.clear(); t.changes = []; t.idempotency.clear(); t.exports.clear();
      t.meta = { ...t.meta, revision: 0, recordCount: 0, minRetainedRevision: 0, epoch: t.meta.epoch + 1, syncState: 'disabled', purge: null, updatedAt: now };
    }
    return Promise.resolve();
  }

  putExportJob(subject: string, job: ExportJob): Promise<void> {
    this.tenants.get(subject)?.exports.set(job.exportId, clone(job));
    return Promise.resolve();
  }

  getExportJob(subject: string, exportId: string): Promise<ExportJob | null> {
    const j = this.tenants.get(subject)?.exports.get(exportId);
    return Promise.resolve(j ? clone(j) : null);
  }
}

export class InMemoryRateLimiter implements RateLimiter {
  private counts = new Map<string, number>();
  allow(subject: string, windowKey: string, limit: number): Promise<boolean> {
    const k = `${subject}|${windowKey}`;
    const n = (this.counts.get(k) ?? 0) + 1;
    this.counts.set(k, n);
    return Promise.resolve(n <= limit);
  }
}
