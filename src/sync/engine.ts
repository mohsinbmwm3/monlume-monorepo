import { z } from 'zod';
import {
  ContentionError,
  IdempotencyExistsError,
  QuotaExceededError,
  VersionConflictError,
  type Repository,
  type StoredRecord,
} from '../repositories/types.js';
import { hashNormalized } from './canonical.js';
import { IMMUTABLE_KINDS, RECORD_SCHEMAS, REFERENCES, SCHEMA_VERSION, mutationSchema, type RecordKind } from './schemas.js';

export type MutationStatus = 'accepted' | 'duplicate' | 'conflict' | 'invalid';

export interface ServerRecordView {
  kind: RecordKind;
  recordId: string;
  version: number;
  deleted: boolean;
  data: Record<string, unknown> | null;
  revision: number;
  updatedAt: string;
}

export interface MutationResult {
  mutationId: string | null;
  status: MutationStatus;
  kind?: RecordKind;
  recordId?: string;
  version?: number;
  revision?: number;
  error?: { code: string; message: string; issues?: { path: string; code: string }[] };
  serverRecord?: ServerRecordView;
}

export interface EngineOptions {
  maxRecordsPerTenant: number;
  /** `demo` provenance is fictional demo data and is rejected unless the stage is local. */
  allowDemo?: boolean;
  now: () => Date;
  maxAttempts?: number;
}

const view = (r: StoredRecord): ServerRecordView => ({
  kind: r.kind,
  recordId: r.recordId,
  version: r.version,
  deleted: r.deleted,
  data: r.data,
  revision: r.revision,
  updatedAt: r.updatedAt,
});

const invalid = (mutationId: string | null, code: string, message: string, issues?: { path: string; code: string }[]): MutationResult => ({
  mutationId,
  status: 'invalid',
  error: { code, message, ...(issues ? { issues } : {}) },
});

function zodIssues(err: z.ZodError): { path: string; code: string }[] {
  // Paths and codes only: never echo submitted values.
  return err.issues.slice(0, 20).map((i) => ({ path: i.path.join('.'), code: i.code }));
}

function looseMutationId(raw: unknown): string | null {
  if (typeof raw === 'object' && raw !== null && 'mutationId' in raw) {
    const parsed = z.uuid().safeParse((raw as { mutationId: unknown }).mutationId);
    if (parsed.success) return parsed.data;
  }
  return null;
}

/**
 * Applies one mutation for one tenant. Each mutation is independent (partial success):
 * results are per mutation, in request order; a failed mutation does not roll back others.
 * Only accepted mutations are recorded for idempotency; conflict/invalid are re-evaluated on retry.
 */
export async function applyMutation(
  repo: Repository,
  subject: string,
  raw: unknown,
  opts: EngineOptions,
): Promise<MutationResult> {
  const parsed = mutationSchema.safeParse(raw);
  if (!parsed.success) return invalid(looseMutationId(raw), 'INVALID_MUTATION', 'Invalid mutation', zodIssues(parsed.error));
  const m = parsed.data;

  let data: Record<string, unknown> | null = null;
  if (m.operation === 'upsert') {
    if (m.data === undefined) return invalid(m.mutationId, 'DATA_REQUIRED', 'upsert requires data');
    const d = RECORD_SCHEMAS[m.kind].safeParse(m.data);
    if (!d.success) return invalid(m.mutationId, 'INVALID_DATA', 'Record data failed validation', zodIssues(d.error));
    data = d.data as Record<string, unknown>;
  } else if (m.data !== undefined) {
    return invalid(m.mutationId, 'DATA_NOT_ALLOWED', 'delete must not include data');
  }

  if (data && opts.allowDemo !== true && containsDemo(data)) {
    return invalid(m.mutationId, 'DEMO_DATA_REJECTED', 'Demo (fictional) data must never be uploaded');
  }

  const requestHash = hashNormalized({ kind: m.kind, recordId: m.recordId, baseVersion: m.baseVersion, operation: m.operation, data });
  const priorResult = async (): Promise<MutationResult | null> => {
    const prior = await repo.getIdempotency(subject, m.mutationId);
    if (!prior) return null;
    if (prior.requestHash !== requestHash) {
      return invalid(m.mutationId, 'IDEMPOTENCY_KEY_REUSED', 'mutationId was already used with a different request');
    }
    const { kind, recordId, version, revision } = prior.result;
    return { mutationId: m.mutationId, status: 'duplicate', kind, recordId, version, revision };
  };

  const attempts = opts.maxAttempts ?? 6;
  for (let attempt = 0; attempt < attempts; attempt++) {
    const dup = await priorResult();
    if (dup) return dup;

    const meta = await repo.getMeta(subject);
    if (!meta || meta.status !== 'active') return invalid(m.mutationId, 'ACCOUNT_INACTIVE', 'Account is not active');
    if (meta.syncState !== 'enabled') return invalid(m.mutationId, 'SYNC_NOT_ENABLED', 'Cloud sync is not enabled for this account');
    const existing = await repo.getRecord(subject, m.kind, m.recordId);

    const currentVersion = existing?.version ?? 0;
    if (currentVersion !== m.baseVersion) {
      return {
        mutationId: m.mutationId,
        status: 'conflict',
        kind: m.kind,
        recordId: m.recordId,
        error: { code: 'VERSION_CONFLICT', message: 'baseVersion does not match the server version' },
        ...(existing ? { serverRecord: view(existing) } : {}),
      };
    }
    if (existing?.deleted) {
      return {
        mutationId: m.mutationId,
        status: 'conflict',
        kind: m.kind,
        recordId: m.recordId,
        error: { code: 'RECORD_DELETED', message: 'Record was deleted; create a new record id' },
        serverRecord: view(existing),
      };
    }
    if (m.operation === 'delete' && !existing) return invalid(m.mutationId, 'NOT_FOUND', 'Record does not exist');
    if (m.operation === 'upsert' && existing && IMMUTABLE_KINDS.has(m.kind)) {
      return invalid(m.mutationId, 'IMMUTABLE_RECORD', 'Source data is insert-only; add a correction record instead');
    }
    if (m.operation === 'upsert' && data) {
      const refError = await checkReferences(repo, subject, m.kind, m.recordId, data);
      if (refError) return invalid(m.mutationId, refError.code, refError.message);
    }

    const now = opts.now().toISOString();
    try {
      const result = await repo.commit(subject, {
        expectedVersion: currentVersion,
        expectedRevision: meta.revision,
        expectedEpoch: meta.epoch,
        record: {
          kind: m.kind,
          recordId: m.recordId,
          version: currentVersion + 1,
          schemaVersion: SCHEMA_VERSION,
          deleted: m.operation === 'delete',
          data: m.operation === 'delete' ? null : data,
          createdAt: existing?.createdAt ?? now,
          updatedAt: now,
        },
        mutationId: m.mutationId,
        requestHash,
        now,
        recordCountDelta: existing ? 0 : 1,
        maxRecords: opts.maxRecordsPerTenant,
      });
      return { mutationId: m.mutationId, status: 'accepted', kind: result.kind, recordId: result.recordId, version: result.version, revision: result.revision };
    } catch (e) {
      if (e instanceof QuotaExceededError) return invalid(m.mutationId, 'QUOTA_EXCEEDED', 'Record quota exceeded');
      if (e instanceof ContentionError || e instanceof VersionConflictError || e instanceof IdempotencyExistsError) continue;
      throw e;
    }
  }
  // Bounded retries exhausted. Retrying with the same mutationId is safe.
  return { mutationId: m.mutationId, status: 'conflict', kind: m.kind, recordId: m.recordId, error: { code: 'CONTENTION', message: 'Concurrent writes; retry the same mutation' } };
}

/** True if any `provenance` field anywhere in the record (including statement lines) is `demo`. */
function containsDemo(v: unknown): boolean {
  if (Array.isArray(v)) return v.some(containsDemo);
  if (v !== null && typeof v === 'object') {
    return Object.entries(v as Record<string, unknown>).some(([k, x]) => (k === 'provenance' && x === 'demo') || containsDemo(x));
  }
  return false;
}

async function checkReferences(
  repo: Repository,
  subject: string,
  kind: RecordKind,
  recordId: string,
  data: Record<string, unknown>,
): Promise<{ code: string; message: string } | null> {
  for (const { field, target } of REFERENCES[kind]) {
    const id = data[field];
    if (typeof id !== 'string') continue;
    // Tenant-scoped lookup: a record id owned by another tenant simply does not exist here.
    const ref = await repo.getRecord(subject, target, id);
    if (!ref || ref.deleted || ref.data === null) return { code: 'REFERENCE_NOT_FOUND', message: `${field} does not reference an existing ${target}` };
    if (typeof ref.data.currency === 'string' && typeof data.currency === 'string' && ref.data.currency !== data.currency) {
      return { code: 'CURRENCY_MISMATCH', message: `currency must match the referenced ${target}` };
    }
    if (field === 'linkedEntryId' && ref.data.cardId !== data.cardId) return { code: 'REFERENCE_NOT_FOUND', message: 'linkedEntryId belongs to a different card' };
    if (field === 'linkedEntryId' && id === recordId) return { code: 'REFERENCE_NOT_FOUND', message: 'linkedEntryId cannot reference itself' };
    if (kind === 'correction' && field === 'statementId') {
      const lines = Array.isArray(ref.data.lines) ? (ref.data.lines as { id?: unknown }[]) : [];
      if (!lines.some((l) => l.id === data.lineId)) return { code: 'REFERENCE_NOT_FOUND', message: 'lineId is not a line of the statement' };
    }
  }
  if (kind === 'statement') {
    // One statement per card and period end (insert-only source data). Checked, not transactional: a racing duplicate
    // from another device is still detected downstream (cross-statement de-duplication and reconciliation).
    const others = await repo.listRecordsOfKind(subject, 'statement');
    if (others.some((o) => !o.deleted && o.recordId !== recordId && o.data?.cardId === data.cardId && o.data?.periodEnd === data.periodEnd)) {
      return { code: 'DUPLICATE_STATEMENT', message: 'A statement for this card and period end already exists' };
    }
  }
  return null;
}
