import { describe, expect, it } from 'vitest';
import { InMemoryRepository } from '../../src/repositories/memory.js';
import { PURGE_MAX_ATTEMPTS, backoffMs, runPurgeCycle } from '../../src/sync/lifecycle.js';
import { IDS, seedMutations } from '../../src/local/seed.js';
import { ALICE, BOB, FIXED_NOW, goal, harness, push, upsert, uuid } from '../helpers.js';

const seeded = async (h = harness()) => {
  const r = await push(h, seedMutations());
  expect(r.body.results.every((x: { status: string }) => x.status === 'accepted')).toBe(true);
  return h;
};
const later = (h: { clock: { now: Date } }, ms: number) => (h.clock.now = new Date(h.clock.now.getTime() + ms));

describe('local-first: sync is explicit opt-in', () => {
  it('a new account holds nothing and every data route says SYNC_NOT_ENABLED (the app keeps working on-device)', async () => {
    const h = harness();
    const me = await h.call({ path: '/v1/me' });
    expect(me.body.sync).toMatchObject({ state: 'not_enrolled', consentVersion: null, requiredConsentVersion: 1 });
    expect(me.body.capabilities.localFirst).toBe(true);
    for (const [method, path] of [['POST', '/v1/sync/push'], ['GET', '/v1/sync/pull'], ['GET', '/v1/overview'], ['GET', '/v1/audit/charges'], ['GET', '/v1/reconciliation'], ['GET', '/v1/cost-of-credit']] as const) {
      const r = await h.call({ method, path, noEnroll: true, body: { schemaVersion: 1, mutations: [upsert('goal', uuid(), goal())] } });
      expect(r.status, path).toBe(403);
      expect(r.body.error.code, path).toBe('SYNC_NOT_ENABLED');
    }
    expect(await h.repo.listRecords(ALICE)).toEqual([]);
  });
  it('enabling requires the current consent version; the choice is recorded with a timestamp', async () => {
    const h = harness();
    const bad = await h.call({ method: 'PUT', path: '/v1/sync/consent', body: { state: 'enabled', consentVersion: 7 } });
    expect(bad.status).toBe(400);
    expect(bad.body.error).toMatchObject({ code: 'CONSENT_VERSION_MISMATCH', requiredConsentVersion: 1 });
    expect((await h.call({ method: 'PUT', path: '/v1/sync/consent', body: { state: 'maybe', consentVersion: 1 } })).status).toBe(400);
    const ok = await h.call({ method: 'PUT', path: '/v1/sync/consent', body: { state: 'enabled', consentVersion: 1 } });
    expect(ok.body.sync).toMatchObject({ state: 'enabled', consentVersion: 1, consentUpdatedAt: FIXED_NOW.toISOString() });
    expect((await h.call({ method: 'PUT', path: '/v1/sync/consent', sub: null, body: {} })).status).toBe(401);
    expect((await h.call({ method: 'PUT', path: '/v1/sync/consent', claims: { scope: 'monlume/read' }, body: { state: 'enabled', consentVersion: 1 } })).status).toBe(403);
  });
  it('turning sync off stops push and pull immediately but keeps the cloud copy until the user deletes it', async () => {
    const h = await seeded();
    expect((await h.call({ method: 'PUT', path: '/v1/sync/consent', body: { state: 'disabled', consentVersion: 1 } })).body.sync.state).toBe('disabled');
    expect((await h.call({ path: '/v1/sync/pull', noEnroll: true })).body.error.code).toBe('SYNC_NOT_ENABLED');
    expect((await h.repo.listRecords(ALICE)).length).toBeGreaterThan(0);
    // re-enabling resumes with the same data and cursors
    await h.call({ method: 'PUT', path: '/v1/sync/consent', body: { state: 'enabled', consentVersion: 1 } });
    expect((await h.call({ path: '/v1/sync/pull' })).status).toBe(200);
  });
  it('a push racing with sync being disabled cannot write', async () => {
    const h = harness();
    await h.enroll();
    const meta = await h.repo.getMeta(ALICE);
    await h.repo.setConsent(ALICE, 'disabled', 1, FIXED_NOW.toISOString());
    await expect(h.repo.commit(ALICE, { expectedVersion: 0, expectedRevision: meta!.revision, expectedEpoch: meta!.epoch, mutationId: uuid(), requestHash: 'h', now: FIXED_NOW.toISOString(), recordCountDelta: 1, maxRecords: 10, record: { kind: 'goal', recordId: 'g1', version: 1, schemaVersion: 1, deleted: false, data: { title: 'x' }, createdAt: 'c', updatedAt: 'u' } })).rejects.toThrow();
    expect(await h.repo.listRecords(ALICE)).toEqual([]);
  });
  it('demo (fictional) data is rejected outside the local stage and accepted locally', async () => {
    const prod = harness(undefined, {}, { stage: 'dev' });
    const demoGoal = upsert('balanceSnapshot', uuid(), { accountId: 'x', balanceMinor: '1', currency: 'INR', balanceType: 'ledger', asOf: '2026-12-30T00:00:00Z', provenance: 'demo' });
    const acct1 = upsert('bankAccount', 'acct-x', { institutionName: 'D', displayName: 'D' });
    const r = await push(prod, [acct1, demoGoal]);
    expect(r.body.results[0].status).toBe('accepted');
    expect(r.body.results[1].error.code).toBe('DEMO_DATA_REJECTED');
    // nested demo provenance (statement lines) is caught too
    const st = upsert('statement', 'stmt-1', { cardId: 'c', periodStart: '2026-01-01', periodEnd: '2026-01-31', openingMinor: '0', printedClosingMinor: '0', sourceId: 's', provenance: 'manual', lines: [{ id: 'l1', statementId: 'stmt-1', cardId: 'c', date: '2026-01-02', title: 't', amountMinor: '1', direction: 'debit', category: 'purchase', provenance: 'demo', sourceRef: '' }] });
    expect((await push(prod, [st])).body.results[0].error.code).toBe('DEMO_DATA_REJECTED');
  });
});

describe('DELETE /v1/sync/data (cloud copy removal) and epochs', () => {
  it('needs recent re-authentication, disables sync at once, and the worker removes the data and bumps the epoch', async () => {
    const h = await seeded();
    const old = Math.floor(h.clock.now.getTime() / 1000) - 3600;
    expect((await h.call({ method: 'DELETE', path: '/v1/sync/data', claims: { auth_time: old } })).body.error.code).toBe('REAUTH_REQUIRED');
    const before = await h.call({ path: '/v1/sync/pull', query: { limit: '2' } });
    const staleCursor: string = before.body.nextCursor;
    const r = await h.call({ method: 'DELETE', path: '/v1/sync/data' });
    expect(r.status).toBe(202);
    expect(r.body).toMatchObject({ status: 'wipe_pending', syncDisabled: true });
    expect((await h.call({ path: '/v1/sync/pull', noEnroll: true })).body.error.code).toBe('SYNC_NOT_ENABLED');
    expect((await h.call({ method: 'PUT', path: '/v1/sync/consent', body: { state: 'enabled', consentVersion: 1 } })).body.error.code).toBe('WIPE_IN_PROGRESS');
    expect((await h.call({ method: 'DELETE', path: '/v1/sync/data' })).status).toBe(202); // idempotent
    const summary = await runPurgeCycle(h.repo, h.clock.now);
    expect(summary).toMatchObject({ due: 1, completed: 1, retried: 0, failedPermanently: 0 });
    expect(await h.repo.listRecords(ALICE)).toEqual([]);
    const meta = await h.repo.getMeta(ALICE);
    expect(meta).toMatchObject({ status: 'active', epoch: 2, revision: 0, recordCount: 0, syncState: 'disabled', purge: null });
    expect(meta!.consentVersion).toBe(1); // consent history kept
    // after re-opting in, a cursor from the previous epoch forces a full resync (never silently skips data)
    await h.call({ method: 'PUT', path: '/v1/sync/consent', body: { state: 'enabled', consentVersion: 1 } });
    const stale = await h.call({ path: '/v1/sync/pull', query: { cursor: staleCursor } });
    expect(stale.status).toBe(410);
    expect(stale.body.error.code).toBe('RESYNC_REQUIRED');
    // the local copy can be pushed again from scratch
    const again = await push(h, [upsert('goal', 'goal-1', goal('Restored'))]);
    expect(again.body.results[0]).toMatchObject({ status: 'accepted', version: 1, revision: 1 });
    expect(again.body.epoch).toBe(2);
    expect((await h.call({ path: '/v1/sync/pull' })).body.changes).toHaveLength(1);
  });
  it('running the worker again is a no-op (idempotent), and does not bump the epoch twice', async () => {
    const h = await seeded();
    await h.call({ method: 'DELETE', path: '/v1/sync/data' });
    await runPurgeCycle(h.repo, h.clock.now);
    expect(await runPurgeCycle(h.repo, h.clock.now)).toMatchObject({ due: 0, completed: 0 });
    expect((await h.repo.getMeta(ALICE))!.epoch).toBe(2);
  });
});

describe('account deletion and purge worker', () => {
  it('requires recent re-authentication', async () => {
    const h = harness();
    const old = Math.floor(h.clock.now.getTime() / 1000) - 3600;
    expect((await h.call({ method: 'DELETE', path: '/v1/account', claims: { auth_time: old } })).body.error.code).toBe('REAUTH_REQUIRED');
    expect((await h.call({ method: 'DELETE', path: '/v1/account', claims: { auth_time: undefined } })).status).toBe(403);
    expect((await h.call({ path: '/v1/me' })).body.user.status).toBe('active');
  });
  it('freezes access immediately even though the token is still valid; delete is idempotent; other tenants unaffected', async () => {
    const h = await seeded();
    const d = await h.call({ method: 'DELETE', path: '/v1/account' });
    expect(d.status).toBe(202);
    expect(d.body).toMatchObject({ status: 'deletion_pending', accessFrozen: true });
    for (const [method, path, body] of [['GET', '/v1/me'], ['GET', '/v1/overview'], ['GET', '/v1/sync/pull'], ['POST', '/v1/account/export'], ['PUT', '/v1/sync/consent', { state: 'enabled', consentVersion: 1 }], ['POST', '/v1/sync/push', { schemaVersion: 1, mutations: [upsert('goal', uuid(), goal())] }]] as const) {
      const r = await h.call({ method, path, body });
      expect(r.status, path).toBe(403);
      expect(r.body.error.code, path).toBe('ACCOUNT_FROZEN');
    }
    expect((await h.call({ method: 'DELETE', path: '/v1/account' })).status).toBe(202);
    expect((await h.call({ path: '/v1/me', sub: BOB })).status).toBe(200);
  });
  it('the worker purges only the deleted tenant, leaves a minimal marker, and a stale token can never revive the account', async () => {
    const h = await seeded();
    await push(h, [upsert('goal', 'bob-goal', goal('bob'))], BOB);
    await h.call({ method: 'DELETE', path: '/v1/account' });
    expect(await runPurgeCycle(h.repo, h.clock.now)).toMatchObject({ due: 1, completed: 1 });
    for (const path of ['/v1/me', '/v1/overview', '/v1/sync/pull']) {
      const r = await h.call({ path });
      expect(r.status, path).toBe(403);
      expect(r.body.error.code, path).toBe('ACCOUNT_DELETED');
    }
    expect(await h.repo.listRecords(ALICE)).toEqual([]);
    expect(await h.repo.queryChanges(ALICE, 0, 100)).toEqual([]);
    expect(await h.repo.getIdempotency(ALICE, seedMutations()[0]!.mutationId)).toBeNull();
    expect(await h.repo.getMeta(ALICE)).toMatchObject({ status: 'deleted', recordCount: 0, purge: null, syncState: 'disabled' });
    expect((await h.repo.listRecords(BOB)).length).toBe(1);
    expect((await h.call({ path: '/v1/sync/pull', sub: BOB })).body.changes).toHaveLength(1);
  });
  it('retries failed purges with exponential backoff, then marks the job failed for an operator; success after transient failures', async () => {
    const repo = new InMemoryRepository();
    const h = harness(repo);
    await seeded(h);
    await h.call({ method: 'DELETE', path: '/v1/account' });
    repo.failPurgeWith = Object.assign(new Error('throttled: secret-account-4242'), { name: 'ThrottlingException' });
    let s = await runPurgeCycle(repo, h.clock.now);
    expect(s).toMatchObject({ due: 1, retried: 1, completed: 0 });
    const job = (await repo.getMeta(ALICE))!.purge!;
    expect(job).toMatchObject({ attempts: 1, failed: false, lastErrorClass: 'ThrottlingException' });
    expect(JSON.stringify(job)).not.toContain('secret-account-4242'); // never store error messages
    expect(Date.parse(job.nextAttemptAt) - h.clock.now.getTime()).toBe(backoffMs(1));
    // not due yet: nothing happens
    expect((await runPurgeCycle(repo, h.clock.now)).due).toBe(0);
    later(h, backoffMs(1) + 1);
    s = await runPurgeCycle(repo, h.clock.now);
    expect(s.retried).toBe(1);
    expect((await repo.getMeta(ALICE))!.purge!.attempts).toBe(2);
    expect(backoffMs(2)).toBe(2 * backoffMs(1));
    expect(backoffMs(50)).toBe(6 * 3_600_000); // capped
    // transient failure clears: the same job completes and the retry state disappears
    repo.failPurgeWith = null;
    later(h, backoffMs(2) + 1);
    expect(await runPurgeCycle(repo, h.clock.now)).toMatchObject({ completed: 1 });
    expect(await repo.getMeta(ALICE)).toMatchObject({ status: 'deleted', purge: null });
  });
  it('gives up after the maximum attempts and stops rescheduling (alarm path)', async () => {
    const repo = new InMemoryRepository();
    const h = harness(repo);
    await seeded(h);
    await h.call({ method: 'DELETE', path: '/v1/account' });
    repo.failPurgeWith = new Error('boom');
    let last = { failedPermanently: 0 };
    for (let i = 0; i < PURGE_MAX_ATTEMPTS; i++) {
      last = await runPurgeCycle(repo, h.clock.now);
      later(h, 7 * 3_600_000);
    }
    expect(last.failedPermanently).toBe(1);
    expect((await repo.getMeta(ALICE))!.purge).toMatchObject({ failed: true, attempts: PURGE_MAX_ATTEMPTS });
    expect((await runPurgeCycle(repo, h.clock.now)).due).toBe(0);
    // still frozen: failure to purge never re-opens access
    expect((await h.call({ path: '/v1/me' })).body.error.code).toBe('ACCOUNT_FROZEN');
  });
});

describe('account data export', () => {
  const exportAll = async (h: ReturnType<typeof harness>, limit = 5, sub = ALICE) => {
    const created = await h.call({ method: 'POST', path: '/v1/account/export', sub });
    expect(created.status).toBe(201);
    const records: any[] = [];
    let cursor: string | undefined;
    let first: any;
    for (let guard = 0; guard < 50; guard++) {
      const page = await h.call({ path: created.body.downloadPath, sub, query: { limit: String(limit), ...(cursor ? { cursor } : {}) } });
      expect(page.status).toBe(200);
      first ??= page.body.manifest;
      records.push(...page.body.records);
      if (!page.body.hasMore) return { created: created.body, records, manifest: first };
      cursor = page.body.nextCursor;
    }
    throw new Error('did not terminate');
  };
  it('exports every live record exactly once across pages, with a manifest; tombstones are not exported', async () => {
    const h = await seeded();
    await push(h, [upsert('goal', 'goal-temp', goal('temp'))]);
    await push(h, [{ mutationId: uuid(), kind: 'goal', recordId: 'goal-temp', baseVersion: 1, operation: 'delete' }]);
    const { created, records, manifest } = await exportAll(h, 4);
    expect(created).toMatchObject({ status: 'ready', recordCount: seedMutations().length });
    expect(records).toHaveLength(seedMutations().length);
    expect(new Set(records.map((r) => `${r.kind}#${r.recordId}`)).size).toBe(records.length);
    expect(records.map((r) => r.recordId)).not.toContain('goal-temp');
    expect(manifest).toMatchObject({ schemaVersion: 1, consistency: 'live', account: { userId: ALICE, status: 'active' }, sync: { state: 'enabled', consentVersion: 1 } });
    expect(records.find((r) => r.recordId === IDS.statement).data.lines).toHaveLength(7);
  });
  it('requires recent re-authentication, write scope to create and read scope to download; allowed when sync is off', async () => {
    const h = await seeded();
    const old = Math.floor(h.clock.now.getTime() / 1000) - 3600;
    expect((await h.call({ method: 'POST', path: '/v1/account/export', claims: { auth_time: old } })).body.error.code).toBe('REAUTH_REQUIRED');
    expect((await h.call({ method: 'POST', path: '/v1/account/export', claims: { scope: 'monlume/read' } })).status).toBe(403);
    await h.call({ method: 'PUT', path: '/v1/sync/consent', body: { state: 'disabled', consentVersion: 1 } });
    const created = await h.call({ method: 'POST', path: '/v1/account/export' });
    expect(created.status).toBe(201);
    expect((await h.call({ path: created.body.downloadPath, claims: { scope: 'monlume/write' } })).status).toBe(403);
    expect((await h.call({ path: created.body.downloadPath })).status).toBe(200);
  });
  it('an export id and cursor belong to one user: other users get 404, tampered cursors 400, expired exports 410', async () => {
    const h = await seeded();
    const created = await h.call({ method: 'POST', path: '/v1/account/export' });
    const path = created.body.downloadPath as string;
    expect((await h.call({ path, sub: BOB })).status).toBe(404);
    const p1 = await h.call({ path, query: { limit: '2' } });
    expect((await h.call({ path, query: { cursor: p1.body.nextCursor, limit: '2' }, sub: BOB })).status).toBe(404);
    expect((await h.call({ path, query: { cursor: `${p1.body.nextCursor}x` } })).status).toBe(400);
    expect((await h.call({ path, query: { cursor: 'garbage' } })).body.error.code).toBe('INVALID_CURSOR');
    expect((await h.call({ path: '/v1/account/export/unknown-id' })).status).toBe(404);
    expect((await h.call({ path: '/v1/account/export/bad id!' })).status).toBe(404);
    later(h, 25 * 3_600_000);
    const expired = await h.call({ path });
    expect(expired.status).toBe(410);
    expect(expired.body.error.code).toBe('EXPORT_EXPIRED');
  });
  it('is limited to 3 exports per day per user', async () => {
    const h = await seeded();
    for (let i = 0; i < 3; i++) expect((await h.call({ method: 'POST', path: '/v1/account/export' })).status).toBe(201);
    expect((await h.call({ method: 'POST', path: '/v1/account/export' })).status).toBe(429);
    later(h, 24 * 3_600_000);
    expect((await h.call({ method: 'POST', path: '/v1/account/export' })).status).toBe(201);
  });
  it('an empty account exports an empty, valid archive', async () => {
    const h = harness();
    const { created, records } = await exportAll(h);
    expect(created.recordCount).toBe(0);
    expect(records).toEqual([]);
  });
  it('export is removed by the purge', async () => {
    const h = await seeded();
    const created = await h.call({ method: 'POST', path: '/v1/account/export' });
    await h.call({ method: 'DELETE', path: '/v1/account' });
    await runPurgeCycle(h.repo, h.clock.now);
    expect(await h.repo.getExportJob(ALICE, created.body.exportId)).toBeNull();
  });
});
