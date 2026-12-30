import { createHmac, timingSafeEqual } from 'node:crypto';
import { ApiError } from '../api/errors.js';

/**
 * Opaque, tenant-bound, HMAC-signed sync cursor: base64url(JSON{v,r}) "." base64url(mac).
 * The MAC covers the subject, so a cursor minted for one tenant fails for every other tenant.
 * The key comes from secure configuration (never from the repo).
 */
const VERSION = 1;

function mac(key: Uint8Array, subject: string, epoch: number, revision: number): Buffer {
  return createHmac('sha256', key).update(`monlume-cursor|v${VERSION}|${subject}|${epoch}|${revision}`).digest();
}

export function encodeCursor(key: Uint8Array, subject: string, epoch: number, revision: number): string {
  const body = Buffer.from(JSON.stringify({ v: VERSION, e: epoch, r: revision })).toString('base64url');
  return `${body}.${mac(key, subject, epoch, revision).toString('base64url')}`;
}

const invalid = () => new ApiError(400, 'INVALID_CURSOR', 'Invalid cursor');

export function decodeCursor(key: Uint8Array, subject: string, cursor: string): { epoch: number; revision: number } {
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
  const { v, e, r } = parsed as { v?: unknown; e?: unknown; r?: unknown };
  if (v !== VERSION || typeof e !== 'number' || !Number.isSafeInteger(e) || e < 1 || typeof r !== 'number' || !Number.isSafeInteger(r) || r < 0) throw invalid();
  const expected = mac(key, subject, e, r);
  const given = Buffer.from(tag, 'base64url');
  if (given.length !== expected.length || !timingSafeEqual(given, expected)) throw invalid();
  return { epoch: e, revision: r };
}

/** Signed opaque position token for other paged resources (export). Bound to subject + scope (e.g. exportId). */
export function signToken(key: Uint8Array, subject: string, scope: string, position: string): string {
  const body = Buffer.from(JSON.stringify({ p: position })).toString('base64url');
  const tag = createHmac('sha256', key).update(`monlume-token|${subject}|${scope}|${body}`).digest('base64url');
  return `${body}.${tag}`;
}

export function verifyToken(key: Uint8Array, subject: string, scope: string, token: string): string {
  if (token.length > 400) throw invalid();
  const [body, tag, extra] = token.split('.');
  if (!body || !tag || extra !== undefined) throw invalid();
  const expected = createHmac('sha256', key).update(`monlume-token|${subject}|${scope}|${body}`).digest();
  const given = Buffer.from(tag, 'base64url');
  if (given.length !== expected.length || !timingSafeEqual(given, expected)) throw invalid();
  try {
    const p = (JSON.parse(Buffer.from(body, 'base64url').toString('utf8')) as { p?: unknown }).p;
    if (typeof p !== 'string') throw invalid();
    return p;
  } catch {
    throw invalid();
  }
}
