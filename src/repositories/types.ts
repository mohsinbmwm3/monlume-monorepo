import type { RecordKind } from '../sync/schemas.js';

export type AccountStatus = 'active' | 'deletion_pending' | 'deleted';

export interface TenantMeta {
  status: AccountStatus;
  /** Per-tenant monotonic revision; every committed mutation increments it by exactly 1. */
  revision: number;
  recordCount: number;
  /** Oldest revision whose change events are retained. Cursors older than this need a resync. */
  minRetainedRevision: number;
  createdAt: string;
  updatedAt: string;
}

export interface StoredRecord {
  kind: RecordKind;
  recordId: string;
  version: number;
  deleted: boolean;
  /** Null for tombstones. */
  data: Record<string, unknown> | null;
  revision: number;
  createdAt: string;
  updatedAt: string;
}

export interface ChangeEvent {
  revision: number;
  kind: RecordKind;
  recordId: string;
  version: number;
  operation: 'upsert' | 'delete';
  data: Record<string, unknown> | null;
  updatedAt: string;
}

export interface MutationResultRecord {
  status: 'accepted';
  mutationId: string;
  kind: RecordKind;
  recordId: string;
  version: number;
  revision: number;
}

export interface IdempotencyItem {
  mutationId: string;
  requestHash: string;
  result: MutationResultRecord;
  createdAt: string;
}

export interface CommitInput {
  /** Record version the caller read (0 = must not exist). */
  expectedVersion: number;
  /** Revision the caller read; commit fails with ContentionError if it moved. */
  expectedRevision: number;
  record: Omit<StoredRecord, 'revision'>;
  mutationId: string;
  requestHash: string;
  now: string;
  /** Change in record count (+1 new record, 0 update/delete). */
  recordCountDelta: number;
  maxRecords: number;
}

export class VersionConflictError extends Error {}
export class ContentionError extends Error {}
export class IdempotencyExistsError extends Error {}
export class QuotaExceededError extends Error {}

/**
 * Persistence boundary. `commit` mirrors a DynamoDB TransactWriteItems of four distinct items:
 * conditional record put, conditional tenant-revision increment, change-log put,
 * idempotency put (attribute_not_exists). All-or-nothing.
 * Every method is scoped by the verified subject; there is no cross-tenant read.
 */
export interface Repository {
  getMeta(subject: string): Promise<TenantMeta | null>;
  /** Conditional create; returns the existing meta if another request created it first. */
  createMeta(subject: string, now: string): Promise<TenantMeta>;
  setStatus(subject: string, status: AccountStatus, now: string): Promise<void>;
  getRecord(subject: string, kind: RecordKind, recordId: string): Promise<StoredRecord | null>;
  getIdempotency(subject: string, mutationId: string): Promise<IdempotencyItem | null>;
  commit(subject: string, input: CommitInput): Promise<MutationResultRecord>;
  /** Strongly consistent, ordered by revision ascending, revisions strictly greater than `after`. */
  queryChanges(subject: string, after: number, limit: number): Promise<ChangeEvent[]>;
  listRecords(subject: string): Promise<StoredRecord[]>;
  /** Removes financial data and operational rows; keeps only a minimal non-financial deleted marker. */
  purgeTenant(subject: string, now: string): Promise<void>;
}

export interface RateLimiter {
  /** Returns true when the request is allowed. */
  allow(subject: string, windowKey: string, limit: number): Promise<boolean>;
}
