import { createHash } from 'node:crypto';

/** Deterministic JSON (sorted keys) used to hash a normalized mutation for idempotency. */
export function canonicalJson(value: unknown): string {
  if (value === null || typeof value !== 'object') return JSON.stringify(value);
  if (Array.isArray(value)) return `[${value.map(canonicalJson).join(',')}]`;
  const entries = Object.entries(value as Record<string, unknown>)
    .filter(([, v]) => v !== undefined)
    .sort(([a], [b]) => (a < b ? -1 : 1));
  return `{${entries.map(([k, v]) => `${JSON.stringify(k)}:${canonicalJson(v)}`).join(',')}}`;
}

export function hashNormalized(value: unknown): string {
  return createHash('sha256').update(canonicalJson(value)).digest('hex');
}
