import { ApiError } from '../api/errors.js';
import { decodeCursor, encodeCursor } from '../security/cursor.js';
import type { Repository } from '../repositories/types.js';

export interface PullResponse {
  changes: {
    revision: number;
    kind: string;
    recordId: string;
    version: number;
    operation: 'upsert' | 'delete';
    data: Record<string, unknown> | null;
    updatedAt: string;
  }[];
  nextCursor: string;
  hasMore: boolean;
  highWaterRevision: number;
}

/**
 * Ordered, tenant-scoped change feed. Revisions are contiguous per tenant (each commit
 * increments by exactly one, atomically with the change item), so a strongly consistent read of
 * "revision > cursor" can neither skip nor repeat a change across pages or concurrent writes.
 */
export async function pullChanges(
  repo: Repository,
  key: Uint8Array,
  subject: string,
  cursor: string | undefined,
  limit: number,
): Promise<PullResponse> {
  const after = cursor === undefined ? 0 : decodeCursor(key, subject, cursor);
  const meta = await repo.getMeta(subject);
  if (!meta) throw new ApiError(404, 'NOT_FOUND', 'Resource not found');
  if (after < meta.minRetainedRevision) throw new ApiError(410, 'RESYNC_REQUIRED', 'Cursor is older than retained history; perform a full resync');
  if (after > meta.revision) throw new ApiError(410, 'RESYNC_REQUIRED', 'Cursor is ahead of server state; perform a full resync');

  const rows = await repo.queryChanges(subject, after, limit + 1);
  const hasMore = rows.length > limit;
  const page = rows.slice(0, limit);
  const last = page.length > 0 ? page[page.length - 1]!.revision : after;
  return {
    changes: page.map((c) => ({ revision: c.revision, kind: c.kind, recordId: c.recordId, version: c.version, operation: c.operation, data: c.data, updatedAt: c.updatedAt })),
    nextCursor: encodeCursor(key, subject, last),
    hasMore,
    highWaterRevision: Math.max(meta.revision, last),
  };
}
