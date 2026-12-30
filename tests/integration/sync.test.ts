import { describe, expect, it } from 'vitest';
import { InMemoryRepository } from '../../src/repositories/memory.js';
import { ContentionError, type CommitInput, type TenantMeta } from '../../src/repositories/types.js';
import { encodeCursor } from '../../src/security/cursor.js';
import { ALICE, BOB, KEY, acct, del, harness, push, upsert, uuid } from '../helpers.js';

const snap = (accountId: string, over: Record<string, unknown> = {}) => ({
  accountId, balanceMinor: '28500000', currency: 'INR', balanceType: 'ledger', asOf: '2026-12-30T12:00:00Z', source: 'manual', ...over,
});
const goal = (name = 'g', over: Record<string, unknown> = {}) => ({ name, currency: 'INR', targetMinor: '1', ...over });
type Res = { status: string; error?: { code: string }; [k: string]: any };

describe('push: validation and envelope', () => {
  it('accepts the brief example once the account exists, with version/revision', async () => {
    const h = harness();
    const accountId = uuid();
    const r = await push(h, [upsert('bankAccount', accountId, acct()), upsert('balanceSnapshot', uuid(), snap(accountId))]);
    expect(r.status).toBe(200);
    expect(r.body.results.map((x: Res) => x.status)).toEqual(['accepted', 'accepted']);
    expect(r.body.results[0]).toMatchObject({ version: 1, revision: 1 });
    expect(r.body.results[1]).toMatchObject({ version: 1, revision: 2 });
    expect(r.body.highWaterRevision).toBe(2);
  });
  it('rejects a snapshot whose account does not exist in this tenant (broken link)', async () => {
    const h = harness();
    const r = await push(h, [upsert('balanceSnapshot', uuid(), snap(uuid()))]);
    expect(r.body.results[0]).toMatchObject({ status: 'invalid', error: { code: 'REFERENCE_NOT_FOUND' } });
  });
  it('rejects references to another tenant’s records', async () => {
    const h = harness();
    const accountId = uuid();
    await push(h, [upsert('bankAccount', accountId, acct())], ALICE);
    const r = await push(h, [upsert('balanceSnapshot', uuid(), snap(accountId))], BOB);
    expect(r.body.results[0].error.code).toBe('REFERENCE_NOT_FOUND');
  });
  it('rejects currency mismatch against the referenced record', async () => {
    const h = harness();
    const accountId = uuid();
    await push(h, [upsert('bankAccount', accountId, acct())]);
    const r = await push(h, [upsert('balanceSnapshot', uuid(), snap(accountId, { currency: 'USD' }))]);
    expect(r.body.results[0].error.code).toBe('CURRENCY_MISMATCH');
  });
  const invalidData: [string, Record<string, unknown>][] = [
    ['float amount', { balanceMinor: '285.50' }],
    ['numeric (non-string) amount', { balanceMinor: 28500000 }],
    ['unsupported currency', { currency: 'XXX' }],
    ['invalid enum', { balanceType: 'spendable' }],
    ['bad timestamp', { asOf: '2026-12-30 12:00' }],
    ['offset timestamp', { asOf: '2026-12-30T12:00:00+05:30' }],
    ['unknown field (full account number)', { fullAccountNumber: '123456789012' }],
    ['unknown source', { source: 'scraped' }],
  ];
  it.each(invalidData)('invalid: %s', async (_n, over) => {
    const h = harness();
    const accountId = uuid();
    await push(h, [upsert('bankAccount', accountId, acct())]);
    const r = await push(h, [upsert('balanceSnapshot', uuid(), snap(accountId, over))]);
    expect(r.body.results[0].status).toBe('invalid');
    expect(r.body.results[0].error.code).toBe('INVALID_DATA');
    expect(r.raw).not.toContain('123456789012'); // never echoes submitted values
  });
  it('rejects negative and zero amounts where positive is required; allows signed balances', async () => {
    const h = harness();
    const cardId = uuid();
    await push(h, [upsert('creditCard', cardId, { issuer: 'Demo', nickname: 'N', currency: 'INR' })]);
    const tx = (amountMinor: string) =>
      upsert('cardTransaction', uuid(), { cardId, kind: 'fee', amountMinor, currency: 'INR', date: '2026-12-10', status: 'billed', source: 'manual' });
    const r = await push(h, [tx('0'), tx('-5'), tx('5')]);
    expect(r.body.results.map((x: Res) => x.status)).toEqual(['invalid', 'invalid', 'accepted']);
    const accountId = uuid();
    const r2 = await push(h, [upsert('bankAccount', accountId, acct()), upsert('balanceSnapshot', uuid(), snap(accountId, { balanceMinor: '-1500' }))]);
    expect(r2.body.results.map((x: Res) => x.status)).toEqual(['accepted', 'accepted']);
  });
  it('statement: dueDate before statementDate is invalid; unknown amounts stay absent (not zero)', async () => {
    const h = harness();
    const cardId = uuid();
    await push(h, [upsert('creditCard', cardId, { issuer: 'D', nickname: 'N', currency: 'INR' })]);
    const base = { cardId, currency: 'INR', statementDate: '2026-12-15', creditLimitMinor: '100', asOf: '2026-12-30T00:00:00Z', source: 'manual' };
    const bad = await push(h, [upsert('cardStatement', uuid(), { ...base, dueDate: '2026-12-01' })]);
    expect(bad.body.results[0].status).toBe('invalid');
    const sid = uuid();
    await push(h, [upsert('cardStatement', sid, { ...base, dueDate: '2027-01-04' })]);
    const pulled = await h.call({ path: '/v1/sync/pull' });
    const c = pulled.body.changes.find((x: { recordId: string }) => x.recordId === sid);
    expect(c.data.remainingBilledMinor).toBeUndefined();
  });
  it('rejects bad envelopes: schemaVersion, empty, too many, malformed JSON, content type, oversize, extras, no body', async () => {
    const h = harness();
    expect((await h.call({ method: 'POST', path: '/v1/sync/push', body: { schemaVersion: 2, mutations: [{}] } })).body.error.code).toBe('UNSUPPORTED_SCHEMA_VERSION');
    expect((await h.call({ method: 'POST', path: '/v1/sync/push', body: { schemaVersion: 1, mutations: [] } })).status).toBe(400);
    const many = Array.from({ length: 26 }, () => upsert('goal', uuid(), goal()));
    expect((await push(h, many)).status).toBe(400);
    expect((await h.call({ method: 'POST', path: '/v1/sync/push', rawBody: '{nope' })).status).toBe(400);
    expect((await h.call({ method: 'POST', path: '/v1/sync/push', rawBody: '{}', headers: { 'content-type': 'text/plain' } })).status).toBe(415);
    const big = JSON.stringify({ schemaVersion: 1, mutations: [{ pad: 'x'.repeat(130 * 1024) }] });
    expect((await h.call({ method: 'POST', path: '/v1/sync/push', rawBody: big })).status).toBe(413);
    expect((await h.call({ method: 'POST', path: '/v1/sync/push', body: { schemaVersion: 1, mutations: [{}], extra: 1 } })).status).toBe(400);
    expect((await h.call({ method: 'POST', path: '/v1/sync/push' })).status).toBe(400);
  });
  it('partial success: a bad mutation does not block good ones; results keep request order', async () => {
    const h = harness();
    const good = upsert('bankAccount', uuid(), acct());
    const r = await push(h, [{ nonsense: true }, good, upsert('bankAccount', uuid(), acct({ currency: 'ZZZ' }))]);
    expect(r.body.results.map((x: Res) => x.status)).toEqual(['invalid', 'accepted', 'invalid']);
    expect(r.body.results[0].mutationId).toBeNull();
    expect(r.body.results[1].mutationId).toBe(good.mutationId);
  });
  it('operation rules: delete with data, upsert without data, delete of unknown record, unknown operation', async () => {
    const h = harness();
    const id = uuid();
    const r = await push(h, [
      { ...del('goal', id, 0), data: { name: 'x' } },
      { mutationId: uuid(), kind: 'goal', recordId: id, baseVersion: 0, operation: 'upsert' },
      del('goal', uuid(), 0),
      { ...upsert('goal', id, {}), operation: 'merge' },
    ]);
    expect(r.body.results.map((x: Res) => x.error?.code)).toEqual(['DATA_NOT_ALLOWED', 'DATA_REQUIRED', 'NOT_FOUND', 'INVALID_MUTATION']);
  });
});

describe('idempotency', () => {
  it('same mutationId + same request → duplicate with the prior result; no second write', async () => {
    const h = harness();
    const m = upsert('bankAccount', uuid(), acct());
    const a = await push(h, [m]);
    const b = await push(h, [m]);
    expect(b.body.results[0]).toMatchObject({ status: 'duplicate', version: 1, revision: a.body.results[0].revision });
    expect(b.body.highWaterRevision).toBe(1);
  });
  it('key order in data does not matter (normalized comparison)', async () => {
    const h = harness();
    const id = uuid();
    const mid = uuid();
    await push(h, [{ ...upsert('bankAccount', id, acct()), mutationId: mid }]);
    const flipped = Object.fromEntries(Object.entries(acct()).reverse());
    const r = await push(h, [{ ...upsert('bankAccount', id, flipped), mutationId: mid }]);
    expect(r.body.results[0].status).toBe('duplicate');
  });
  it('same mutationId with a different payload is rejected', async () => {
    const h = harness();
    const id = uuid();
    const mid = uuid();
    await push(h, [{ ...upsert('bankAccount', id, acct()), mutationId: mid }]);
    const r = await push(h, [{ ...upsert('bankAccount', id, acct({ displayName: 'Changed' })), mutationId: mid }]);
    expect(r.body.results[0]).toMatchObject({ status: 'invalid', error: { code: 'IDEMPOTENCY_KEY_REUSED' } });
  });
  it('is tenant-scoped: another tenant may reuse a mutationId', async () => {
    const h = harness();
    const mid = uuid();
    await push(h, [{ ...upsert('bankAccount', uuid(), acct()), mutationId: mid }], ALICE);
    const r = await push(h, [{ ...upsert('bankAccount', uuid(), acct()), mutationId: mid }], BOB);
    expect(r.body.results[0].status).toBe('accepted');
  });
  it('retrying a whole batch after a lost response writes once', async () => {
    const h = harness();
    const batch = [upsert('bankAccount', uuid(), acct()), upsert('goal', uuid(), goal())];
    await push(h, batch);
    const r = await push(h, batch);
    expect(r.body.results.map((x: Res) => x.status)).toEqual(['duplicate', 'duplicate']);
    expect(r.body.highWaterRevision).toBe(2);
  });
});

describe('versioning, conflicts and tombstones', () => {
  it('stale baseVersion → conflict with the server copy; client resolves explicitly', async () => {
    const h = harness();
    const id = uuid();
    await push(h, [upsert('bankAccount', id, acct())]);
    const dev1 = await push(h, [upsert('bankAccount', id, acct({ displayName: 'Device one' }), 1)]);
    expect(dev1.body.results[0]).toMatchObject({ status: 'accepted', version: 2 });
    const dev2 = await push(h, [upsert('bankAccount', id, acct({ displayName: 'Device two' }), 1)]);
    const res = dev2.body.results[0];
    expect(res.status).toBe('conflict');
    expect(res.error.code).toBe('VERSION_CONFLICT');
    expect(res.serverRecord).toMatchObject({ version: 2, data: { displayName: 'Device one' } });
    const resolved = await push(h, [upsert('bankAccount', id, acct({ displayName: 'Merged' }), res.serverRecord.version)]);
    expect(resolved.body.results[0]).toMatchObject({ status: 'accepted', version: 3 });
  });
  it('baseVersion 0 on an existing record, or ahead of the server, conflicts (no silent overwrite)', async () => {
    const h = harness();
    const id = uuid();
    await push(h, [upsert('goal', id, goal('a'))]);
    const r = await push(h, [upsert('goal', id, goal('b'), 0), upsert('goal', id, goal('c'), 9)]);
    expect(r.body.results.map((x: Res) => x.status)).toEqual(['conflict', 'conflict']);
  });
  it('delete produces a tombstone; later upsert/delete conflicts; tombstone appears in pull', async () => {
    const h = harness();
    const id = uuid();
    await push(h, [upsert('goal', id, goal('a'))]);
    const d = await push(h, [del('goal', id, 1)]);
    expect(d.body.results[0]).toMatchObject({ status: 'accepted', version: 2 });
    const again = await push(h, [upsert('goal', id, goal('z'), 2), del('goal', id, 2)]);
    expect(again.body.results.map((x: Res) => x.error?.code)).toEqual(['RECORD_DELETED', 'RECORD_DELETED']);
    const pulled = await h.call({ path: '/v1/sync/pull' });
    expect(pulled.body.changes.at(-1)).toMatchObject({ operation: 'delete', data: null, version: 2 });
  });
  it('a snapshot cannot reference a deleted account', async () => {
    const h = harness();
    const accountId = uuid();
    await push(h, [upsert('bankAccount', accountId, acct())]);
    await push(h, [del('bankAccount', accountId, 1)]);
    const r = await push(h, [upsert('balanceSnapshot', uuid(), snap(accountId))]);
    expect(r.body.results[0].error.code).toBe('REFERENCE_NOT_FOUND');
  });
  it('two devices racing on the same record concurrently: exactly one wins', async () => {
    const h = harness();
    const id = uuid();
    await push(h, [upsert('goal', id, goal('a'))]);
    const [a, b] = await Promise.all([
      push(h, [upsert('goal', id, goal('dev-a'), 1)]),
      push(h, [upsert('goal', id, goal('dev-b'), 1)]),
    ]);
    expect([a.body.results[0].status, b.body.results[0].status].sort()).toEqual(['accepted', 'conflict']);
  });
  it('revision contention is retried (bounded) and surfaces CONTENTION if it never clears', async () => {
    class Flaky extends InMemoryRepository {
      fails = 2;
      override commit(s: string, i: CommitInput) {
        if (this.fails-- > 0) return Promise.reject(new ContentionError());
        return super.commit(s, i);
      }
    }
    const ok = await push(harness(new Flaky()), [upsert('goal', uuid(), goal())]);
    expect(ok.body.results[0].status).toBe('accepted');
    class Always extends InMemoryRepository {
      override commit() {
        return Promise.reject(new ContentionError());
      }
    }
    const bad = await push(harness(new Always()), [upsert('goal', uuid(), goal())]);
    expect(bad.body.results[0]).toMatchObject({ status: 'conflict', error: { code: 'CONTENTION' } });
  });
  it('enforces the per-tenant record quota', async () => {
    const h = harness(undefined, { maxRecordsPerTenant: 2 });
    const r = await push(h, Array.from({ length: 3 }, () => upsert('goal', uuid(), goal())));
    expect(r.body.results.map((x: Res) => x.status)).toEqual(['accepted', 'accepted', 'invalid']);
    expect(r.body.results[2].error.code).toBe('QUOTA_EXCEEDED');
  });
});

describe('tenant isolation', () => {
  it('same recordId in two tenants are independent; reads never leak', async () => {
    const h = harness();
    const id = uuid();
    await push(h, [upsert('goal', id, goal('alice-goal'))], ALICE);
    const b = await push(h, [upsert('goal', id, goal('bob-goal'))], BOB);
    expect(b.body.results[0]).toMatchObject({ status: 'accepted', version: 1, revision: 1 });
    const pa = await h.call({ path: '/v1/sync/pull', sub: ALICE });
    const pb = await h.call({ path: '/v1/sync/pull', sub: BOB });
    expect(JSON.stringify(pa.body)).not.toContain('bob-goal');
    expect(JSON.stringify(pb.body)).not.toContain('alice-goal');
  });
  it('bob cannot update or delete alice’s record by id, and learns nothing about it', async () => {
    const h = harness();
    const id = uuid();
    await push(h, [upsert('goal', id, goal('alice-goal'))], ALICE);
    const r = await push(h, [del('goal', id, 1), upsert('goal', id, goal('hijack'), 1)], BOB);
    expect(r.body.results.map((x: Res) => x.status)).toEqual(['conflict', 'conflict']);
    expect(r.body.results.every((x: Res) => x.serverRecord === undefined)).toBe(true);
    expect(JSON.stringify(r.body)).not.toContain('alice-goal');
    expect((await h.call({ path: '/v1/sync/pull', sub: ALICE })).body.changes).toHaveLength(1);
  });
});

describe('pull: ordering, pagination, cursors', () => {
  type H = ReturnType<typeof harness>;
  const seed = async (h: H, n: number, sub = ALICE) => {
    for (let i = 0; i < n; i++) await push(h, [upsert('goal', uuid(), goal(`g${i}`))], sub);
  };
  const drain = async (h: H, limit: number) => {
    const seen: number[] = [];
    let cursor: string | undefined;
    for (let guard = 0; guard < 100; guard++) {
      const r = await h.call({ path: '/v1/sync/pull', query: { limit: String(limit), ...(cursor ? { cursor } : {}) } });
      expect(r.status).toBe(200);
      seen.push(...r.body.changes.map((c: { revision: number }) => c.revision));
      cursor = r.body.nextCursor;
      if (!r.body.hasMore) return seen;
    }
    throw new Error('did not terminate');
  };
  it('pages in revision order with no gaps or duplicates', async () => {
    const h = harness();
    await seed(h, 23);
    expect(await drain(h, 5)).toEqual(Array.from({ length: 23 }, (_, i) => i + 1));
  });
  it('writes between pages are neither missed nor duplicated; the final cursor is replay-safe', async () => {
    const h = harness();
    await seed(h, 7);
    const p1 = await h.call({ path: '/v1/sync/pull', query: { limit: '5' } });
    expect(p1.body.hasMore).toBe(true);
    await seed(h, 4); // writes by another device between pages
    const p2 = await h.call({ path: '/v1/sync/pull', query: { limit: '100', cursor: p1.body.nextCursor } });
    const revs = [...p1.body.changes, ...p2.body.changes].map((c: { revision: number }) => c.revision);
    expect(revs).toEqual(Array.from({ length: 11 }, (_, i) => i + 1));
    expect(p2.body.hasMore).toBe(false);
    const idle = await h.call({ path: '/v1/sync/pull', query: { cursor: p2.body.nextCursor } });
    expect(idle.body.changes).toEqual([]);
    expect(idle.body.nextCursor).toBe(p2.body.nextCursor);
    await seed(h, 1);
    const more = await h.call({ path: '/v1/sync/pull', query: { cursor: p2.body.nextCursor } });
    expect(more.body.changes.map((c: { revision: number }) => c.revision)).toEqual([12]);
  });
  it('concurrent pushes from many devices yield a contiguous, duplicate-free feed', async () => {
    const h = harness();
    // Clients retry CONTENTION with the same mutationId (safe by idempotency).
    const withRetry = async (m: ReturnType<typeof upsert>) => {
      for (let n = 0; n < 50; n++) {
        const r = await push(h, [m]);
        if (r.body.results[0].error?.code !== 'CONTENTION') return r.body.results[0].status as string;
      }
      throw new Error('never settled');
    };
    const out = await Promise.all(Array.from({ length: 20 }, (_, i) => withRetry(upsert('goal', uuid(), goal(`c${i}`)))));
    expect(out.every((s) => s === 'accepted' || s === 'duplicate')).toBe(true);
    expect(await drain(h, 7)).toEqual(Array.from({ length: 20 }, (_, i) => i + 1));
  });
  it('retrying the same page returns the same data', async () => {
    const h = harness();
    await seed(h, 6);
    const a = await h.call({ path: '/v1/sync/pull', query: { limit: '3' } });
    const b = await h.call({ path: '/v1/sync/pull', query: { limit: '3' } });
    expect(b.body).toEqual(a.body);
  });
  it('rejects tampered, foreign-tenant and malformed cursors, invalid limits and unknown params', async () => {
    const h = harness();
    await seed(h, 2);
    await seed(h, 2, BOB);
    const a = await h.call({ path: '/v1/sync/pull', query: { limit: '1' } });
    const cursorA: string = a.body.nextCursor;
    expect((await h.call({ path: '/v1/sync/pull', sub: BOB, query: { cursor: cursorA } })).body.error.code).toBe('INVALID_CURSOR');
    const [body, tag] = cursorA.split('.') as [string, string];
    const forged = Buffer.from(JSON.stringify({ v: 1, r: 0 })).toString('base64url');
    expect((await h.call({ path: '/v1/sync/pull', query: { cursor: `${forged}.${tag}` } })).status).toBe(400);
    expect((await h.call({ path: '/v1/sync/pull', query: { cursor: `${body}.AAAA` } })).status).toBe(400);
    expect((await h.call({ path: '/v1/sync/pull', query: { cursor: 'garbage' } })).status).toBe(400);
    for (const limit of ['0', '101', '-1', 'abc', '1.5']) expect((await h.call({ path: '/v1/sync/pull', query: { limit } })).status, limit).toBe(400);
    expect((await h.call({ path: '/v1/sync/pull', query: { unknown: '1' } })).status).toBe(400);
  });
  it('cursor ahead of the server (e.g. restored backup) → 410 RESYNC_REQUIRED, not silent loss', async () => {
    const h = harness();
    await seed(h, 2);
    const r = await h.call({ path: '/v1/sync/pull', query: { cursor: encodeCursor(KEY, ALICE, 50) } });
    expect(r.status).toBe(410);
    expect(r.body.error.code).toBe('RESYNC_REQUIRED');
  });
  it('cursor older than retained history → 410 RESYNC_REQUIRED', async () => {
    class Trimmed extends InMemoryRepository {
      override async getMeta(s: string): Promise<TenantMeta | null> {
        const m = await super.getMeta(s);
        return m ? { ...m, minRetainedRevision: 2 } : m;
      }
    }
    const h = harness(new Trimmed());
    await seed(h, 3);
    const r = await h.call({ path: '/v1/sync/pull', query: { cursor: encodeCursor(KEY, ALICE, 1) } });
    expect(r.status).toBe(410);
    expect(r.body.error.code).toBe('RESYNC_REQUIRED');
  });
});
