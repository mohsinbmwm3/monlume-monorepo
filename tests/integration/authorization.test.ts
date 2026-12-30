import { describe, expect, it } from 'vitest';
import { ROUTE_POLICIES } from '../../src/api/app.js';
import { ALICE, BOB, FIXED_NOW, acct, harness, push, rid, upsert, uuid } from '../helpers.js';

const nowS = Math.floor(FIXED_NOW.getTime() / 1000);
const concrete = (p: string) => p.replace('{exportId}', 'exp-1');
const protectedRoutes = ROUTE_POLICIES.filter((p) => p.scope !== null);
const callAll = (h: ReturnType<typeof harness>, opts: { sub?: string; claims?: Record<string, unknown> } = {}) =>
  Promise.all(protectedRoutes.map(async (p) => ({ p, r: await h.call({ method: p.method, path: concrete(p.path), sub: opts.sub ?? ALICE, noEnroll: true, ...(opts.claims ? { claims: opts.claims as never } : {}) }) })));

describe('scope separation', () => {
  it.each(protectedRoutes.filter((p) => p.scope !== null))('$method $path rejects a token that has every scope except its own', async (p) => {
    const others = ['monlume/read', 'monlume/write', 'monlume/export', 'monlume/account-delete'].filter((s) => s !== p.scope).join(' ');
    const h = harness();
    const r = await h.call({ method: p.method, path: concrete(p.path), claims: { scope: others }, noEnroll: true });
    expect(r.status).toBe(403);
    expect(r.body.error.code).toBe('INSUFFICIENT_SCOPE');
  });

  it('a normal read/write session can neither export nor delete', async () => {
    const h = harness();
    const claims = { scope: 'monlume/read monlume/write' };
    expect((await h.call({ method: 'POST', path: '/v1/account/export', claims })).status).toBe(403);
    expect((await h.call({ method: 'DELETE', path: '/v1/account', claims })).status).toBe(403);
    expect((await h.repo.getMeta(ALICE))?.status ?? 'active').toBe('active');
  });
});

describe('recent authentication', () => {
  const sensitive = ROUTE_POLICIES.filter((p) => p.recentAuth);
  it.each(sensitive)('$method $path rejects missing, stale and future auth_time (a refreshed token does not count)', async (p) => {
    const h = harness();
    for (const authTime of [undefined, nowS - 301, nowS - 86_400]) {
      const r = await h.call({ method: p.method, path: concrete(p.path), claims: { auth_time: authTime }, noEnroll: true });
      expect(r.status, String(authTime)).toBe(403);
      expect(r.body.error.code).toBe('REAUTH_REQUIRED');
    }
    const future = await h.call({ method: p.method, path: concrete(p.path), claims: { auth_time: nowS + 3600 }, noEnroll: true });
    expect(future.status).toBe(401);
    expect((await h.repo.getMeta(ALICE))?.status).toBe('active');
  });

  it('a fresh sign-in is accepted', async () => {
    const h = harness();
    expect((await h.call({ method: 'DELETE', path: '/v1/sync/data', claims: { auth_time: nowS - 299 } })).status).toBe(202);
  });
});

describe('token claim hygiene', () => {
  it.each([
    ['lifetime longer than one hour', { iat: nowS - 10, exp: nowS + 7200 }],
    ['issued in the future', { iat: nowS + 3600, exp: nowS + 4000 }],
    ['non-numeric iat', { iat: 'x' as unknown as number }],
    ['non-numeric exp', { exp: 'soon' as unknown as number }],
    ['empty scope', { scope: '' }],
  ])('rejects %s', async (_n, claims) => {
    const h = harness();
    const r = await h.call({ path: '/v1/me', claims: claims as never });
    expect([401, 403]).toContain(r.status);
  });

  it('accepts a normal 10 minute token', async () => {
    const h = harness();
    expect((await h.call({ path: '/v1/me', claims: { iat: nowS - 60, exp: nowS + 540 } })).status).toBe(200);
  });

  it.each([
    ['null context', null],
    ['claims as a string', 'sub=x'],
    ['claims as an array', ['sub']],
  ])('malformed trusted authorizer context (%s) fails closed', async (_n, claims) => {
    const h = harness();
    const r = await h.call({ path: '/v1/me', rawClaims: claims as never });
    expect(r.status).toBe(401);
  });
});

describe('account states', () => {
  it('deletion-pending: every route except delete is frozen, nothing can be written', async () => {
    const h = harness();
    await push(h, [upsert('bankAccount', rid('acct'), acct())]);
    expect((await h.call({ method: 'DELETE', path: '/v1/account' })).status).toBe(202);
    for (const { p, r } of await callAll(h)) {
      if (p.allowFrozen) continue;
      expect(r.status, `${p.method} ${p.path}`).toBe(403);
      expect(r.body.error.code).toBe('ACCOUNT_FROZEN');
    }
    expect((await h.repo.listRecords(ALICE)).length).toBe(1); // untouched until the worker runs
  });

  it('deleted: a still-valid token cannot read, write, re-consent or recreate data', async () => {
    const h = harness();
    await push(h, [upsert('bankAccount', rid('acct'), acct())]);
    await h.call({ method: 'DELETE', path: '/v1/account' });
    await h.repo.purgeAccount(ALICE, FIXED_NOW.toISOString());
    for (const { p, r } of await callAll(h)) {
      expect(r.status, `${p.method} ${p.path}`).toBe(403);
      expect(r.body.error.code).toBe('ACCOUNT_DELETED');
    }
    const consent = await h.call({ method: 'PUT', path: '/v1/sync/consent', body: { state: 'enabled', consentVersion: 1 } });
    expect(consent.body.error.code).toBe('ACCOUNT_DELETED');
    expect(await h.repo.listRecords(ALICE)).toEqual([]);
    expect((await h.repo.getMeta(ALICE))?.syncState).not.toBe('enabled');
  });

  it("one user's deletion does not affect another", async () => {
    const h = harness();
    await h.call({ method: 'DELETE', path: '/v1/account', sub: ALICE });
    expect((await h.call({ path: '/v1/me', sub: BOB })).status).toBe(200);
  });
});

describe('object-level authorization', () => {
  it("a second user's export id, cursor and records are not reachable", async () => {
    const h = harness();
    await push(h, [upsert('bankAccount', rid('acct'), acct())], ALICE);
    const created = await h.call({ method: 'POST', path: '/v1/account/export', sub: ALICE });
    expect(created.status).toBe(201);
    const id = created.body.exportId as string;
    const bob = await h.call({ path: `/v1/account/export/${id}`, sub: BOB });
    expect([403, 404]).toContain(bob.status);
    expect(bob.raw).not.toContain('Demo Bank');
    const alicePage = await h.call({ path: `/v1/account/export/${id}`, query: { limit: '1' }, sub: ALICE });
    expect(alicePage.status).toBe(200);
    if (alicePage.body.nextCursor) {
      const stolen = await h.call({ path: `/v1/account/export/${id}`, query: { cursor: alicePage.body.nextCursor }, sub: BOB });
      expect(stolen.status).toBeGreaterThanOrEqual(400);
    }
  });
});

describe('no sensitive data in logs or error bodies', () => {
  const [M0, M1, M2] = ['Zebra Marker Bank', '777123456', 'ZZ-SECRET-NOTE'] as [string, string, string];
  const MARKERS = [M0, M1, M2];
  it('across every route, valid and invalid', async () => {
    const h = harness();
    const marked = acct({ institutionName: M0, displayName: M2 });
    const id = rid('acct');
    const pushed = await push(h, [upsert('bankAccount', id, marked), upsert('balanceSnapshot', rid('bal'), { accountId: id, currency: 'INR', balanceMinor: '777123456', asOf: '2026-12-30T12:00:00Z', provenance: 'manual' })]);
    expect(pushed.status).toBe(200);
    const bodies: string[] = [];
    // invalid payloads that carry the markers must not be echoed back
    for (const body of [
      { schemaVersion: 1, mutations: [upsert('bankAccount', id, { ...marked, unknownField: M2 })] },
      { schemaVersion: 1, mutations: [upsert('balanceSnapshot', rid('bal'), { accountId: id, currency: 'INR', balanceMinor: `${M1}.5`, asOf: 'x' })] },
      { schemaVersion: 1, mutations: [upsert('bankAccount', 'bad id with spaces ' + M0, marked)] },
    ]) bodies.push((await h.call({ method: 'POST', path: '/v1/sync/push', body })).raw);
    bodies.push((await h.call({ method: 'POST', path: '/v1/sync/push', rawBody: `{"x":"${M0}"` })).raw);
    bodies.push((await h.call({ path: '/v1/sync/pull', query: { cursor: M0 } })).raw);
    bodies.push((await h.call({ path: `/v1/account/export/${M2}` })).raw);
    bodies.push((await h.call({ path: '/v1/nope/' + M0 })).raw);
    for (const p of protectedRoutes) await h.call({ method: p.method, path: concrete(p.path), query: { cursor: M0, from: M1 } });
    for (const b of bodies) for (const m of MARKERS) expect(b).not.toContain(m);
    const logs = h.logs.join('\n');
    for (const m of [...MARKERS, 'Bearer', 'eyJ', ALICE]) expect(logs).not.toContain(m);
  });
});

describe('abuse bounds', () => {
  it('rejects excessive batch size and oversized pages without side effects', async () => {
    const h = harness();
    const many = Array.from({ length: 26 }, () => upsert('goal', rid('g'), { title: 'g', currency: 'INR', targetMinor: '1' }));
    expect((await push(h, many)).status).toBe(400);
    expect((await h.call({ path: '/v1/sync/pull', query: { limit: '101' } })).status).toBe(400);
    expect((await h.repo.getMeta(ALICE))?.revision ?? 0).toBe(0);
  });
  it('a cursor signed with a different key (for example after key rotation) is rejected with the documented code', async () => {
    const a = harness();
    await push(a, [upsert('bankAccount', rid('acct'), acct())]);
    const page = await a.call({ path: '/v1/sync/pull' });
    const other = harness(a.repo, {}, {});
    other.config.cursorKey = new Uint8Array(32).fill(9);
    const r = await other.call({ path: '/v1/sync/pull', query: { cursor: page.body.nextCursor } });
    expect(r.status).toBe(400);
    expect(r.body.error.code).toBe('INVALID_CURSOR');
  });
});
void uuid;
