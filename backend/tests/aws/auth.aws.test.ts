import { describe, expect, it } from 'vitest';

/**
 * REAL AWS verification. Skipped unless all of these are set. MONLUME_AWS_LIVE is a separate switch so that tokens left in a
 * shell can't make an ordinary `npm test` call the deployed stack.
 *   MONLUME_AWS_LIVE=1         run against the deployed stack
 *   MONLUME_AWS_API_URL        base URL of a deployed dev stack, e.g. https://abc.execute-api.us-east-1.amazonaws.com
 *   MONLUME_AWS_ACCESS_TOKEN   access token of a synthetic test user (scopes read+write only)
 *   MONLUME_AWS_ID_TOKEN       ID token of the same user
 *   MONLUME_AWS_EXPIRED_TOKEN  an expired access token (optional)
 * Use synthetic users only. Tokens are read from the environment and never logged.
 * These checks exercise what local tests cannot: API Gateway's JWT signature, issuer, audience and expiry verification.
 */
const BASE = process.env.MONLUME_AWS_API_URL;
const ACCESS = process.env.MONLUME_AWS_ACCESS_TOKEN ?? '';
const ID = process.env.MONLUME_AWS_ID_TOKEN ?? '';
const EXPIRED = process.env.MONLUME_AWS_EXPIRED_TOKEN;

const call = (path: string, token?: string, method = 'GET', body?: string) =>
  fetch(`${BASE}${path}`, { method, headers: { ...(token ? { authorization: `Bearer ${token}` } : {}), ...(body ? { 'content-type': 'application/json' } : {}) }, ...(body ? { body } : {}) });

describe.runIf(process.env.MONLUME_AWS_LIVE === '1' && BASE && ACCESS && ID)('deployed stack: authentication at the real API Gateway boundary', () => {
  it('health is public; every other route rejects a missing token', async () => {
    expect((await call('/health')).status).toBe(200);
    for (const [m, p] of [['GET', '/v1/me'], ['POST', '/v1/sync/push'], ['GET', '/v1/overview'], ['DELETE', '/v1/account'], ['POST', '/v1/account/export']] as const) {
      expect((await call(p, undefined, m)).status, `${m} ${p}`).toBe(401);
    }
  });
  it('rejects garbage and a token with a tampered signature', async () => {
    expect((await call('/v1/me', 'not-a-jwt')).status).toBe(401);
    const flipped = ACCESS.slice(0, -2) + (ACCESS.endsWith('AA') ? 'BB' : 'AA');
    expect((await call('/v1/me', flipped)).status).toBe(401);
  });
  it('rejects a payload swapped under a valid signature', async () => {
    const [h, , s] = ACCESS.split('.');
    const payload = Buffer.from(JSON.stringify({ sub: 'someone-else-0001', scope: 'monlume/read monlume/write monlume/export monlume/account-delete' })).toString('base64url');
    expect((await call('/v1/me', `${h}.${payload}.${s}`)).status).toBe(401);
  });
  it('rejects the ID token', async () => {
    expect([401, 403]).toContain((await call('/v1/me', ID)).status);
  });
  it.runIf(EXPIRED)('rejects an expired token', async () => {
    expect((await call('/v1/me', EXPIRED)).status).toBe(401);
  });
  it('enforces scopes at the gateway: a read+write token cannot export or delete', async () => {
    expect((await call('/v1/account/export', ACCESS, 'POST')).status).toBe(403);
    expect((await call('/v1/account', ACCESS, 'DELETE')).status).toBe(403);
  });
  it('authenticated responses are no-store and carry no CORS headers', async () => {
    const r = await call('/v1/me', ACCESS);
    expect(r.status).toBe(200);
    expect(r.headers.get('cache-control')).toBe('no-store');
    expect(r.headers.get('access-control-allow-origin')).toBeNull();
  });
  it('unknown routes do not reveal anything', async () => {
    expect([401, 404]).toContain((await call('/v1/does-not-exist', ACCESS)).status);
  });
  it('plain HTTP is not served', async () => {
    const insecure = BASE!.replace(/^https:/, 'http:');
    const r = await fetch(`${insecure}/health`).catch(() => null);
    expect(r === null || r.status >= 400 || r.url.startsWith('https:')).toBe(true);
  });
});
