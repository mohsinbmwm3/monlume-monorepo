import { createHmac, timingSafeEqual } from 'node:crypto';
import { ApiError } from '../api/errors.js';

/**
 * Opaque, tenant-bound, HMAC-signed sync cursor: base64url(JSON{v,r}) "." base64url(mac).
 * The MAC covers the subject, so a cursor minted for one tenant fails for every other tenant.
 * The key comes from secure configuration (never from the repo).
 */
const VERSION = 1;

function mac(key: Uint8Array, subject: string, revision: number): Buffer {
  return createHmac('sha256', key).update(`monlume-cursor|v${VERSION}|${subject}|${revision}`).digest();
}

export function encodeCursor(key: Uint8Array, subject: string, revision: number): string {
  const body = Buffer.from(JSON.stringify({ v: VERSION, r: revision })).toString('base64url');
  return `${body}.${mac(key, subject, revision).toString('base64url')}`;
}

const invalid = () => new ApiError(400, 'INVALID_CURSOR', 'Invalid cursor');

export function decodeCursor(key: Uint8Array, subject: string, cursor: string): number {
  if (cursor.length > 200) throw invalid();
  const parts = cursor.split('.');
  if (parts.length !== 2) throw invalid();
  const [body, tag] = parts as [string, string];
  let parsed: unknown;
  try {
    parsed = JSON.parse(Buffer.from(body, 'base64url').toString('utf8'));
  } catch {
    throw invalid();
  }
  if (typeof parsed !== 'object' || parsed === null) throw invalid();
  const { v, r } = parsed as { v?: unknown; r?: unknown };
  if (v !== VERSION || typeof r !== 'number' || !Number.isSafeInteger(r) || r < 0) throw invalid();
  const expected = mac(key, subject, r);
  const given = Buffer.from(tag, 'base64url');
  if (given.length !== expected.length || !timingSafeEqual(given, expected)) throw invalid();
  return r;
}
