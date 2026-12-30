import { SCHEMA_VERSION, type RecordKind } from './schemas.js';

/**
 * Schema migration policy (see docs/SYNC.md).
 * - Every stored record and change event carries the `schemaVersion` it was written under.
 * - Reads (pull, export) pass data through `upgradeData`, so old rows are upgraded lazily without a bulk rewrite.
 * - A migration step must be pure, total and idempotent, and may only add/rename/derive fields.
 * - The server accepts pushes for every version in SUPPORTED_SCHEMA_VERSIONS and rejects others with a
 *   400 that lists the supported versions, so an out-of-date client knows to update rather than retry.
 * Today there is a single version, so the registry is empty; the test suite enforces that a chain exists from every
 * historical version to the current one.
 */
type Step = (data: Record<string, unknown>) => Record<string, unknown>;
export const MIGRATIONS: Partial<Record<number, Partial<Record<RecordKind | '*', Step>>>> = {
  // Example for a future v2:  1: { cardSnapshot: (d) => ({ ...d, newField: 'x' }) },  // upgrades v1 -> v2
};

export function upgradeData(kind: RecordKind, from: number, data: Record<string, unknown> | null): Record<string, unknown> | null {
  if (data === null || from === SCHEMA_VERSION) return data;
  if (from > SCHEMA_VERSION) throw new Error('record written by a newer schema version');
  let cur = data;
  for (let v = from; v < SCHEMA_VERSION; v++) {
    const step = MIGRATIONS[v]?.[kind] ?? MIGRATIONS[v]?.['*'];
    if (step) cur = step(cur);
  }
  return cur;
}
