import type { RecordKind } from '../sync/schemas.js';
import {
  ContentionError,
  IdempotencyExistsError,
  QuotaExceededError,
  VersionConflictError,
  type AccountStatus,
  type ChangeEvent,
  type CommitInput,
  type IdempotencyItem,
  type MutationResultRecord,
  type RateLimiter,
  type Repository,
  type StoredRecord,
  type TenantMeta,
} from './types.js';

interface Tenant {
  meta: TenantMeta;
  records: Map<string, StoredRecord>;
  changes: ChangeEvent[];
  idempotency: Map<string, IdempotencyItem>;
}

const key = (kind: RecordKind, id: string) => `${kind}#${id}`;
const clone = <T>(v: T): T => structuredClone(v);

/** In-memory fake with the same atomic/conditional semantics as the DynamoDB repository. */
export class InMemoryRepository implements Repository {
  private tenants = new Map<string, Tenant>();

  getMeta(subject: string): Promise<TenantMeta | null> {
    const t = this.tenants.get(subject);
    return Promise.resolve(t ? clone(t.meta) : null);
  }

  createMeta(subject: string, now: string): Promise<TenantMeta> {
    let t = this.tenants.get(subject);
    if (!t) {
      t = {
        meta: { status: 'active', revision: 0, recordCount: 0, minRetainedRevision: 0, createdAt: now, updatedAt: now },
        records: new Map(),
        changes: [],
        idempotency: new Map(),
      };
      this.tenants.set(subject, t);
    }
    return Promise.resolve(clone(t.meta));
  }

  setStatus(subject: string, status: AccountStatus, now: string): Promise<void> {
    const t = this.tenants.get(subject);
    if (t) {
      t.meta.status = status;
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
    if (!t || t.meta.status !== 'active') return Promise.reject(new VersionConflictError('tenant inactive'));
    // Evaluate every condition before applying any write (all-or-nothing).
    if (t.idempotency.has(input.mutationId)) return Promise.reject(new IdempotencyExistsError());
    const existing = t.records.get(key(input.record.kind, input.record.recordId));
    if ((existing?.version ?? 0) !== input.expectedVersion) return Promise.reject(new VersionConflictError());
    if (t.meta.revision !== input.expectedRevision) return Promise.reject(new ContentionError());
    if (input.recordCountDelta > 0 && t.meta.recordCount + input.recordCountDelta > input.maxRecords) {
      return Promise.reject(new QuotaExceededError());
    }

    const revision = t.meta.revision + 1;
    const stored: StoredRecord = { ...clone(input.record), revision };
    t.records.set(key(stored.kind, stored.recordId), stored);
    t.meta.revision = revision;
    t.meta.recordCount += input.recordCountDelta;
    t.meta.updatedAt = input.now;
    t.changes.push({
      revision,
      kind: stored.kind,
      recordId: stored.recordId,
      version: stored.version,
      operation: stored.deleted ? 'delete' : 'upsert',
      data: clone(stored.data),
      updatedAt: stored.updatedAt,
    });
    const result: MutationResultRecord = {
      status: 'accepted',
      mutationId: input.mutationId,
      kind: stored.kind,
      recordId: stored.recordId,
      version: stored.version,
      revision,
    };
    t.idempotency.set(input.mutationId, {
      mutationId: input.mutationId,
      requestHash: input.requestHash,
      result,
      createdAt: input.now,
    });
    return Promise.resolve(clone(result));
  }

  queryChanges(subject: string, after: number, limit: number): Promise<ChangeEvent[]> {
    const t = this.tenants.get(subject);
    if (!t) return Promise.resolve([]);
    return Promise.resolve(clone(t.changes.filter((c) => c.revision > after).slice(0, limit)));
  }

  listRecords(subject: string): Promise<StoredRecord[]> {
    const t = this.tenants.get(subject);
    return Promise.resolve(t ? clone([...t.records.values()]) : []);
  }

  purgeTenant(subject: string, now: string): Promise<void> {
    const t = this.tenants.get(subject);
    if (t) {
      t.records.clear();
      t.changes = [];
      t.idempotency.clear();
      t.meta = { status: 'deleted', revision: 0, recordCount: 0, minRetainedRevision: 0, createdAt: t.meta.createdAt, updatedAt: now };
    }
    return Promise.resolve();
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
