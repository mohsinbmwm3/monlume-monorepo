import { ApiError } from '../api/errors.js';
import type { ExportJob, Repository, TenantMeta } from '../repositories/types.js';
import { signToken, verifyToken } from '../security/cursor.js';
import { upgradeData } from './migrations.js';
import { SCHEMA_VERSION } from './schemas.js';

export const EXPORT_TTL_MS = 24 * 3_600_000;
export const EXPORTS_PER_DAY = 3;

/** Creates an export manifest. Pages are then read with `exportPage`; no files, URLs or buckets are involved. */
export async function createExport(repo: Repository, subject: string, meta: TenantMeta, now: Date, newId: () => string): Promise<ExportJob> {
  const live = (await repo.listRecords(subject)).filter((r) => !r.deleted);
  const job: ExportJob = {
    exportId: newId(), createdAt: now.toISOString(), expiresAt: new Date(now.getTime() + EXPORT_TTL_MS).toISOString(),
    revisionAtCreation: meta.revision, recordCount: live.length, schemaVersion: SCHEMA_VERSION,
  };
  await repo.putExportJob(subject, job);
  return job;
}

export async function exportPage(
  repo: Repository, key: Uint8Array, subject: string, meta: TenantMeta, exportId: string, cursor: string | undefined, limit: number, now: Date,
) {
  const job = await repo.getExportJob(subject, exportId);
  if (!job) throw new ApiError(404, 'NOT_FOUND', 'Resource not found'); // same answer for unknown and other-tenant ids
  if (Date.parse(job.expiresAt) <= now.getTime()) throw new ApiError(410, 'EXPORT_EXPIRED', 'Export expired; request a new one');
  const after = cursor === undefined ? null : verifyToken(key, subject, `export:${exportId}`, cursor);
  const { records, lastKey } = await repo.listRecordsPage(subject, after, limit);
  return {
    manifest: {
      exportId: job.exportId, createdAt: job.createdAt, expiresAt: job.expiresAt, schemaVersion: job.schemaVersion,
      revisionAtCreation: job.revisionAtCreation, recordCount: job.recordCount, currentRevision: meta.revision,
      /** Pages read live state, so records may be newer than revisionAtCreation; `version`/`updatedAt` say which. */
      consistency: 'live',
      account: { userId: subject, createdAt: meta.createdAt, status: meta.status },
      sync: { state: meta.syncState, consentVersion: meta.consentVersion, consentUpdatedAt: meta.consentUpdatedAt },
    },
    records: records.filter((r) => !r.deleted).map((r) => ({
      kind: r.kind, recordId: r.recordId, version: r.version, schemaVersion: SCHEMA_VERSION, data: upgradeData(r.kind, r.schemaVersion, r.data), createdAt: r.createdAt, updatedAt: r.updatedAt,
    })),
    nextCursor: lastKey === null ? null : signToken(key, subject, `export:${exportId}`, lastKey),
    hasMore: lastKey !== null,
  };
}
