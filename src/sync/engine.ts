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
import { RECORD_SCHEMAS, REFERENCES, mutationSchema, type RecordKind } from './schemas.js';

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
    if (m.operation === 'upsert' && data) {
      const refError = await checkReferences(repo, subject, m.kind, data);
      if (refError) return invalid(m.mutationId, refError.code, refError.message);
    }

    const now = opts.now().toISOString();
    try {
      const result = await repo.commit(subject, {
        expectedVersion: currentVersion,
        expectedRevision: meta.revision,
        record: {
          kind: m.kind,
          recordId: m.recordId,
          version: currentVersion + 1,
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

async function checkReferences(
  repo: Repository,
  subject: string,
  kind: RecordKind,
  data: Record<string, unknown>,
): Promise<{ code: string; message: string } | null> {
  const refs: { field: string; target: RecordKind }[] = [...REFERENCES[kind]];
  if (kind === 'cardTransaction') refs.push({ field: 'linkedRecordId', target: 'cardTransaction' });
  for (const { field, target } of refs) {
    const id = data[field];
    if (typeof id !== 'string') continue;
    // Tenant-scoped lookup: a record id owned by another tenant simply does not exist here.
    const ref = await repo.getRecord(subject, target, id);
    if (!ref || ref.deleted || ref.data === null) return { code: 'REFERENCE_NOT_FOUND', message: `${field} does not reference an existing ${target}` };
    if (field !== 'linkedRecordId' && typeof ref.data.currency === 'string' && ref.data.currency !== data.currency) {
      return { code: 'CURRENCY_MISMATCH', message: `currency must match the referenced ${target}` };
    }
  }
  if (kind === 'cardTransaction' && typeof data.linkedRecordId === 'string') {
    const linked = await repo.getRecord(subject, 'cardTransaction', data.linkedRecordId);
    if (linked?.data && linked.data.cardId !== data.cardId) return { code: 'REFERENCE_NOT_FOUND', message: 'linkedRecordId belongs to a different card' };
  }
  return null;
}
