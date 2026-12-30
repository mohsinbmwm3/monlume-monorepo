import { describe, expect, it } from 'vitest';
import { ALICE, BOB, FIXED_NOW, acct, harness, push, upsert, uuid } from '../helpers.js';
import { syntheticClaims } from '../../src/local/identities.js';

describe('health', () => {
  it('is public, minimal, and exposes nothing', async () => {
    const h = harness();
    const r = await h.call({ path: '/health', sub: null });
    expect(r.status).toBe(200);
    expect(r.body).toEqual({ status: 'ok' });
  });
});

describe('fail-closed authentication', () => {
  const protectedRoutes: [string, string][] = [
    ['GET', '/v1/me'], ['POST', '/v1/sync/push'], ['GET', '/v1/sync/pull'], ['GET', '/v1/overview'],
    ['GET', '/v1/audit/charges'], ['POST', '/v1/plan/preview'], ['POST', '/v1/account/export'], ['DELETE', '/v1/account'],
  ];
  it.each(protectedRoutes)('%s %s without authorizer context → 401', async (method, path) => {
    const h = harness();
    const r = await h.call({ method, path, sub: null });
    expect(r.status).toBe(401);
    expect(r.body.error.code).toBe('UNAUTHENTICATED');
  });

  const bad: [string, Record<string, unknown>][] = [
    ['ID token (token_use=id)', { token_use: 'id' }],
    ['wrong issuer', { iss: 'https://evil.example/pool' }],
    ['wrong client', { client_id: 'other-client' }],
    ['expired', { exp: Math.floor(FIXED_NOW.getTime() / 1000) - 1 }],
    ['missing subject', { sub: '' }],
    ['malformed subject', { sub: 'a b/../c' }],
    ['missing scope claim', { scope: undefined }],
  ];
  it.each(bad)('rejects %s', async (_n, claims) => {
    const h = harness();
    const r = await h.call({ path: '/v1/me', claims: claims as never });
    expect(r.status).toBe(401);
  });

  it('rejects non-object / empty claims', async () => {
    const h = harness();
    expect((await h.call({ path: '/v1/me', rawClaims: {} })).status).toBe(401);
  });

  it('ignores identity supplied by the client (headers, query, body)', async () => {
    const h = harness();
    await push(h, [upsert('bankAccount', uuid(), acct())], ALICE);
    const r = await h.call({ path: '/v1/me', sub: BOB, headers: { 'x-user-id': ALICE }, query: { userId: ALICE } });
    expect(r.status).toBe(200);
    expect(r.body.user.userId).toBe(BOB);
  });
});

describe('scopes (deny by default)', () => {
  it('read-only token cannot push, delete or export', async () => {
    const h = harness();
    const claims = { scope: 'monlume/read' };
    for (const [method, path] of [['POST', '/v1/sync/push'], ['POST', '/v1/account/export'], ['DELETE', '/v1/account']] as const) {
      const r = await h.call({ method, path, claims, body: { schemaVersion: 1, mutations: [] } });
      expect(r.status, path).toBe(403);
      expect(r.body.error.code).toBe('INSUFFICIENT_SCOPE');
    }
  });
  it('write-only token cannot read', async () => {
    const h = harness();
    for (const path of ['/v1/me', '/v1/overview', '/v1/sync/pull']) {
      expect((await h.call({ path, claims: { scope: 'monlume/write' } })).status, path).toBe(403);
    }
  });
  it('unrelated scope grants nothing (substring/prefix tricks)', async () => {
    const h = harness();
    for (const scope of ['openid profile', 'monlume/readwrite', 'monlume/read2', 'xmonlume/read']) {
      expect((await h.call({ path: '/v1/me', claims: { scope } })).status, scope).toBe(403);
    }
  });
});

describe('hygiene', () => {
  it('sets no-store and security headers, no CORS headers, echoes request id', async () => {
    const h = harness();
    const r = await h.call({ path: '/v1/me' });
    expect(r.headers['cache-control']).toBe('no-store');
    expect(r.headers['x-content-type-options']).toBe('nosniff');
    expect(r.headers['strict-transport-security']).toBeDefined();
    expect(Object.keys(r.headers).some((k) => k.startsWith('access-control'))).toBe(false);
    expect(r.headers['x-request-id']).toBe('local-req');
  });
  it('unknown routes are generic 404; errors carry requestId', async () => {
    const h = harness();
    const r = await h.call({ path: '/v1/admin/impersonate', sub: null });
    expect(r.status).toBe(404);
    expect(r.body.error).toEqual({ code: 'NOT_FOUND', message: 'Resource not found', requestId: 'local-req' });
    expect((await h.call({ method: 'POST', path: '/health', sub: null })).status).toBe(404);
  });
  it('unhandled failures return a sanitized 500 and log no message', async () => {
    const h = harness({ getMeta: () => Promise.reject(new Error('secret-account-4242')) } as never);
    const r = await h.call({ path: '/v1/me' });
    expect(r.status).toBe(500);
    expect(r.raw).not.toContain('secret-account-4242');
    expect(h.logs.join('\n')).not.toContain('secret-account-4242');
  });
  it('logs only allowlisted fields and never tokens, bodies or amounts', async () => {
    const h = harness();
    await push(h, [upsert('bankAccount', uuid(), acct({ displayName: 'PRIVATE-NAME-XYZ' }))]);
    await h.call({ path: '/v1/me', headers: { authorization: 'Bearer eyJsecret.token.value' } });
    const all = h.logs.join('\n');
    expect(all).not.toMatch(/PRIVATE-NAME-XYZ|eyJsecret|Bearer|test-alice/);
    for (const l of h.logs) expect(Object.keys(JSON.parse(l)).every((k) => ['level', 'msg', 'requestId', 'route', 'status', 'resultClass', 'durationMs', 'errorCode', 'mutationCount', 'changeCount'].includes(k))).toBe(true);
  });
});

describe('/v1/me', () => {
  it('returns state, capabilities and schema version; first call provisions the account', async () => {
    const h = harness();
    const r = await h.call({ path: '/v1/me' });
    expect(r.status).toBe(200);
    expect(r.body.user.status).toBe('active');
    expect(r.body.schemaVersion).toBe(1);
    expect(r.body.capabilities.planPreview).toBe(false);
    expect(r.body.user.email).toBeUndefined();
    void syntheticClaims;
  });
});

describe('rate limiting', () => {
  it('limits per subject per window, independent across subjects', async () => {
    const h = harness(undefined, { requestsPerMinutePerSubject: 3 });
    for (let i = 0; i < 3; i++) expect((await h.call({ path: '/v1/me' })).status).toBe(200);
    const r = await h.call({ path: '/v1/me' });
    expect(r.status).toBe(429);
    expect((await h.call({ path: '/v1/me', sub: BOB })).status).toBe(200);
  });
});
