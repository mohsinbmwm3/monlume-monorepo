import { ApiError } from '../api/errors.js';
import type { Repository, TenantMeta } from '../repositories/types.js';
import { encodeCursor, signToken, verifyToken } from '../security/cursor.js';
import { upgradeData } from './migrations.js';
import { SCHEMA_VERSION } from './schemas.js';

/**
 * Full-resync path for a device that must rebuild its server mirror (expired/reset cursor, new device after
 * change-log compaction). Records are read page by page (live state); `snapshotRevision` is the tenant
 * revision read BEFORE the first page. After the last page the client continues with `resumeCursor`
 * (a normal pull cursor at snapshotRevision): any write that raced with the snapshot has a higher revision,
 * so it is delivered by pull and applied idempotently by version. Nothing is missed; a record may be seen twice.
 */
export async function snapshotPage(repo: Repository, key: Uint8Array, subject: string, meta: TenantMeta, cursor: string | undefined, limit: number) {
  let after: string | null = null;
  let snapshotRevision = meta.revision;
  if (cursor !== undefined) {
    let parsed: { a?: unknown; r?: unknown; e?: unknown };
    try {
      parsed = JSON.parse(verifyToken(key, subject, 'snapshot', cursor)) as typeof parsed;
    } catch (e) {
      if (e instanceof ApiError) throw e;
      throw new ApiError(400, 'INVALID_CURSOR', 'Invalid cursor');
    }
    if (typeof parsed.r !== 'number' || typeof parsed.e !== 'number') throw new ApiError(400, 'INVALID_CURSOR', 'Invalid cursor');
    if (parsed.e !== meta.epoch) throw new ApiError(410, 'RESYNC_REQUIRED', 'Cloud data was reset; restart the snapshot');
    after = typeof parsed.a === 'string' ? parsed.a : null;
    snapshotRevision = parsed.r;
  }
  const { records, lastKey } = await repo.listRecordsPage(subject, after, limit);
  return {
    epoch: meta.epoch,
    snapshotRevision,
    records: records.filter((r) => !r.deleted).map((r) => ({
      kind: r.kind, recordId: r.recordId, version: r.version, schemaVersion: SCHEMA_VERSION, data: upgradeData(r.kind, r.schemaVersion, r.data), updatedAt: r.updatedAt,
    })),
    nextCursor: lastKey === null ? null : signToken(key, subject, 'snapshot', JSON.stringify({ a: lastKey, r: snapshotRevision, e: meta.epoch })),
    hasMore: lastKey !== null,
    /** Present on the last page: pass it to GET /v1/sync/pull to continue incrementally. */
    resumeCursor: lastKey === null ? encodeCursor(key, subject, meta.epoch, snapshotRevision) : null,
  };
}
