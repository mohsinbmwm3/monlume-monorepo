import type { RecordKind } from '../sync/schemas.js';

export type AccountStatus = 'active' | 'deletion_pending' | 'deleted';
/** Cloud sync is opt-in: accounts start `not_enrolled` and hold no financial data until the user enables it. */
export type SyncState = 'not_enrolled' | 'enabled' | 'disabled';
export type PurgeKind = 'account' | 'cloudData';

export interface PurgeJob {
  kind: PurgeKind;
  attempts: number;
  nextAttemptAt: string;
  /** Set when retries are exhausted; the job stops being scheduled and needs an operator. */
  failed: boolean;
  lastErrorClass?: string | undefined;
  requestedAt: string;
}

export interface TenantMeta {
  status: AccountStatus;
  /** Per-tenant monotonic revision; every committed mutation increments it by exactly 1. */
  revision: number;
  /** Incremented when cloud data is wiped; cursors from an older epoch require a full resync. */
  epoch: number;
  recordCount: number;
  /** Oldest revision whose change events are retained. Cursors older than this need a resync. */
  minRetainedRevision: number;
  syncState: SyncState;
  consentVersion: number | null;
  consentUpdatedAt: string | null;
  purge: PurgeJob | null;
  createdAt: string;
  updatedAt: string;
}

export interface StoredRecord {
  kind: RecordKind;
  recordId: string;
  version: number;
  /** Schema version the data was written under (see sync/migrations.ts). */
  schemaVersion: number;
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
  schemaVersion: number;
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
  /** Epoch the caller read; a wipe in between fails the commit. */
  expectedEpoch: number;
  record: Omit<StoredRecord, 'revision'>;
  mutationId: string;
  requestHash: string;
  now: string;
  /** Change in record count (+1 new record, 0 update/delete). */
  recordCountDelta: number;
  maxRecords: number;
}

export interface ExportJob {
  exportId: string;
  createdAt: string;
  expiresAt: string;
  revisionAtCreation: number;
  recordCount: number;
  schemaVersion: number;
}

export class VersionConflictError extends Error {}
export class ContentionError extends Error {}
export class IdempotencyExistsError extends Error {}
export class QuotaExceededError extends Error {}

/**
 * Persistence boundary. `commit` mirrors a DynamoDB TransactWriteItems of four distinct items:
 * conditional record put, conditional tenant-meta update (revision, epoch, status, sync state, quota),
 * change-log put, idempotency put (attribute_not_exists). All-or-nothing.
 * Every method is scoped by the verified subject; there is no cross-tenant read.
 */
export interface Repository {
  getMeta(subject: string): Promise<TenantMeta | null>;
  /** Conditional create; returns the existing meta if another request created it first. */
  createMeta(subject: string, now: string): Promise<TenantMeta>;
  setConsent(subject: string, state: SyncState, consentVersion: number, now: string): Promise<void>;
  getRecord(subject: string, kind: RecordKind, recordId: string): Promise<StoredRecord | null>;
  getIdempotency(subject: string, mutationId: string): Promise<IdempotencyItem | null>;
  commit(subject: string, input: CommitInput): Promise<MutationResultRecord>;
  /** Strongly consistent, ordered by revision ascending, revisions strictly greater than `after`. */
  queryChanges(subject: string, after: number, limit: number): Promise<ChangeEvent[]>;
  listRecords(subject: string): Promise<StoredRecord[]>;
  listRecordsOfKind(subject: string, kind: RecordKind): Promise<StoredRecord[]>;
  /** Ordered by `kind#recordId`; `after` is the last key returned by the previous page. */
  listRecordsPage(subject: string, after: string | null, limit: number): Promise<{ records: StoredRecord[]; lastKey: string | null }>;

  // ---- Deletion / wipe jobs (executed by the purge worker) ----
  /** Freezes the account immediately and schedules a full purge. Idempotent. */
  scheduleAccountDeletion(subject: string, now: string): Promise<void>;
  /** Disables sync immediately and schedules removal of cloud data (account stays). Idempotent. */
  scheduleCloudWipe(subject: string, now: string): Promise<void>;
  /** Subjects whose purge job is due (eventually consistent index; fine for job discovery). */
  listDuePurges(now: string, limit: number): Promise<string[]>;
  recordPurgeAttempt(subject: string, job: Pick<PurgeJob, 'attempts' | 'nextAttemptAt' | 'failed' | 'lastErrorClass'>, now: string): Promise<void>;
  /** Idempotent and resumable. Removes records, changes, idempotency, export and rate rows; keeps a minimal marker. */
  purgeAccount(subject: string, now: string): Promise<void>;
  /** Idempotent and resumable. Removes records/changes/idempotency/exports, bumps epoch, keeps the account and consent history. */
  wipeCloudData(subject: string, now: string): Promise<void>;

  // ---- Export jobs ----
  putExportJob(subject: string, job: ExportJob): Promise<void>;
  getExportJob(subject: string, exportId: string): Promise<ExportJob | null>;
}

export interface RateLimiter {
  /** Returns true when the request is allowed. `ttlSeconds` bounds how long the counter row lives. */
  allow(subject: string, windowKey: string, limit: number, ttlSeconds?: number): Promise<boolean>;
}
