import { afterEach, describe, expect, it } from 'vitest';
import { InMemoryRepository } from '../../src/repositories/memory.js';
import type { CommitInput } from '../../src/repositories/types.js';
import { MIGRATIONS, upgradeData } from '../../src/sync/migrations.js';
import { ALICE, goal, harness, push, upsert, uuid } from '../helpers.js';

/** Throws a non-retryable infrastructure error after `n` successful commits (simulates a crash mid-batch). */
class CrashAfter extends InMemoryRepository {
  committed = 0;
  constructor(private n: number) { super(); }
  override commit(s: string, i: CommitInput) {
    if (this.committed >= this.n) return Promise.reject(new Error('connection reset'));
    this.committed++;
    return super.commit(s, i);
  }
}

describe('interrupted synchronization', () => {
  it('a batch interrupted mid-way is safely retried: committed mutations come back as duplicates, the rest are applied once', async () => {
    const repo = new CrashAfter(2);
    const h = harness(repo);
    const batch = Array.from({ length: 5 }, (_, i) => upsert('goal', `goal-${i}`, goal(`g${i}`)));
    const first = await push(h, batch);
    expect(first.status).toBe(500); // the client sees a failure and keeps the outbox
    expect(repo.committed).toBe(2);
    repo.committed = -100; // infrastructure recovers
    const retry = await push(h, batch);
    expect(retry.body.results.map((r: any) => r.status)).toEqual(['duplicate', 'duplicate', 'accepted', 'accepted', 'accepted']);
    expect(retry.body.highWaterRevision).toBe(5);
    const pulled = await h.call({ path: '/v1/sync/pull' });
    expect(pulled.body.changes.map((c: any) => c.recordId)).toEqual(['goal-0', 'goal-1', 'goal-2', 'goal-3', 'goal-4']);
  });
  it('a lost response followed by a retry with an edited payload for the same mutationId is refused, not merged', async () => {
    const h = harness();
    const m = upsert('goal', 'goal-1', goal('original'));
    await push(h, [m]);
    const r = await push(h, [{ ...m, data: goal('edited offline') }]);
    expect(r.body.results[0].error.code).toBe('IDEMPOTENCY_KEY_REUSED');
  });
  it('a pull interrupted between pages resumes from the last applied cursor without gaps or repeats', async () => {
    const h = harness();
    for (let i = 0; i < 9; i++) await push(h, [upsert('goal', `goal-${i}`, goal(`g${i}`))]);
    const p1 = await h.call({ path: '/v1/sync/pull', query: { limit: '4' } });
    // the device crashed before persisting p1's cursor: it re-requests from the start and gets the same page
    expect((await h.call({ path: '/v1/sync/pull', query: { limit: '4' } })).body).toEqual(p1.body);
    const p2 = await h.call({ path: '/v1/sync/pull', query: { limit: '4', cursor: p1.body.nextCursor } });
    const p3 = await h.call({ path: '/v1/sync/pull', query: { limit: '4', cursor: p2.body.nextCursor } });
    expect([...p1.body.changes, ...p2.body.changes, ...p3.body.changes].map((c: any) => c.revision)).toEqual([1, 2, 3, 4, 5, 6, 7, 8, 9]);
    expect(p3.body.hasMore).toBe(false);
  });
});

describe('devices offline for a long time', () => {
  it('a device whose cursor predates retained history gets 410, then a full pull rebuilds everything', async () => {
    class Trimmed extends InMemoryRepository {
      floor = 0;
      override async getMeta(s: string) {
        const m = await super.getMeta(s);
        return m ? { ...m, minRetainedRevision: this.floor } : m;
      }
      override async queryChanges(s: string, after: number, limit: number) {
        return (await super.queryChanges(s, after, limit)).filter((c) => c.revision > this.floor);
      }
    }
    const repo = new Trimmed();
    const h = harness(repo);
    for (let i = 0; i < 6; i++) await push(h, [upsert('goal', `goal-${i}`, goal(`g${i}`))]);
    const old = (await h.call({ path: '/v1/sync/pull', query: { limit: '2' } })).body.nextCursor;
    repo.floor = 4; // history compacted below revision 4
    const stale = await h.call({ path: '/v1/sync/pull', query: { cursor: old } });
    expect(stale.status).toBe(410);
    expect(stale.body.error.code).toBe('RESYNC_REQUIRED');
    // a fresh pull cannot start below retained history either: the server points at the snapshot path
    const scratch = await h.call({ path: '/v1/sync/pull' });
    expect(scratch.status).toBe(410);
    expect(scratch.body.error.snapshotPath).toBe('/v1/sync/snapshot');
    // documented recovery: page through the snapshot, then continue incrementally from resumeCursor
    const seen: string[] = [];
    let cursor: string | undefined;
    let resume: string | null = null;
    for (let guard = 0; guard < 20 && resume === null; guard++) {
      const page = await h.call({ path: '/v1/sync/snapshot', query: { limit: '2', ...(cursor ? { cursor } : {}) } });
      expect(page.status).toBe(200);
      seen.push(...page.body.records.map((r: any) => r.recordId));
      if (guard === 0) await push(h, [upsert('goal', 'goal-late', goal('late'))]); // a write racing with the snapshot
      cursor = page.body.nextCursor ?? undefined;
      resume = page.body.resumeCursor;
    }
    // the racing write may or may not be in the snapshot (live read); it is never lost either way
    expect(seen.filter((x) => x !== 'goal-late')).toEqual(['goal-0', 'goal-1', 'goal-2', 'goal-3', 'goal-4', 'goal-5']);
    repo.floor = 0;
    const tail = await h.call({ path: '/v1/sync/pull', query: { cursor: resume! } });
    expect(tail.body.changes.map((c: any) => c.recordId)).toEqual(['goal-late']); // always delivered by the incremental pull (applied idempotently by version)
  });
  it('a brand-new device pulls the full history in order and ends at the same high-water mark as the pusher', async () => {
    const h = harness();
    await push(h, [upsert('goal', 'a', goal()), upsert('goal', 'b', goal())]);
    await push(h, [upsert('goal', 'a', goal('edited'), 1)]);
    const all = await h.call({ path: '/v1/sync/pull' });
    expect(all.body.changes.map((c: any) => [c.recordId, c.version])).toEqual([['a', 1], ['b', 1], ['a', 2]]);
    expect(all.body.highWaterRevision).toBe(3);
  });
});

describe('conflict resolution contract', () => {
  it('edit/edit: loser receives the winner’s record; edit/delete: the editor is told the record is gone; delete/edit likewise', async () => {
    const h = harness();
    await push(h, [upsert('goal', 'g1', goal('base')), upsert('goal', 'g2', goal('base'))]);
    await push(h, [upsert('goal', 'g1', goal('win'), 1)]);
    await push(h, [{ mutationId: uuid(), kind: 'goal', recordId: 'g2', baseVersion: 1, operation: 'delete' }]);
    const r = await push(h, [upsert('goal', 'g1', goal('lose'), 1), upsert('goal', 'g2', goal('lose'), 1)]);
    expect(r.body.results[0]).toMatchObject({ status: 'conflict', error: { code: 'VERSION_CONFLICT' }, serverRecord: { version: 2, deleted: false, data: { title: 'win' } } });
    expect(r.body.results[1]).toMatchObject({ status: 'conflict', error: { code: 'VERSION_CONFLICT' }, serverRecord: { version: 2, deleted: true, data: null } });
  });
  it('a conflicting mutation is not remembered: after resolving, resubmitting with a new mutationId works', async () => {
    const h = harness();
    await push(h, [upsert('goal', 'g1', goal('base'))]);
    await push(h, [upsert('goal', 'g1', goal('win'), 1)]);
    const lost = upsert('goal', 'g1', goal('mine'), 1);
    expect((await push(h, [lost])).body.results[0].status).toBe('conflict');
    expect((await push(h, [{ ...lost, baseVersion: 2, mutationId: uuid() }])).body.results[0]).toMatchObject({ status: 'accepted', version: 3 });
  });
});

describe('schema versions and migrations', () => {
  afterEach(() => { delete MIGRATIONS[0]; });
  it('rejects unsupported schema versions and tells the client what is supported', async () => {
    const h = harness();
    for (const v of [0, 2, 99]) {
      const r = await h.call({ method: 'POST', path: '/v1/sync/push', body: { schemaVersion: v, mutations: [upsert('goal', 'a', goal())] } });
      expect(r.status).toBe(400);
      expect(r.body.error).toMatchObject({ code: 'UNSUPPORTED_SCHEMA_VERSION', supportedSchemaVersions: [1] });
    }
    expect((await h.call({ path: '/v1/me' })).body).toMatchObject({ schemaVersion: 1, supportedSchemaVersions: [1] });
  });
  it('is a no-op for current data, refuses data from a newer schema, and applies registered steps lazily', () => {
    const d = { title: 't' };
    expect(upgradeData('goal', 1, d)).toBe(d);
    expect(upgradeData('goal', 1, null)).toBeNull();
    expect(() => upgradeData('goal', 2, d)).toThrow();
    MIGRATIONS[0] = { goal: (x) => ({ ...x, title: x.name }) };
    expect(upgradeData('goal', 0, { name: 'old' })).toEqual({ name: 'old', title: 'old' });
    expect(upgradeData('loan', 0, { name: 'old' })).toEqual({ name: 'old' }); // no step for this kind: unchanged
  });
  it('pull and export serve rows written under an older schema version upgraded, labelled with the current version', async () => {
    const repo = new InMemoryRepository();
    const h = harness(repo);
    await h.enroll();
    const meta = (await repo.getMeta(ALICE))!;
    await repo.commit(ALICE, { expectedVersion: 0, expectedRevision: meta.revision, expectedEpoch: meta.epoch, mutationId: uuid(), requestHash: 'h', now: '2026-12-30T00:00:00.000Z', recordCountDelta: 1, maxRecords: 10, record: { kind: 'goal', recordId: 'old-goal', version: 1, schemaVersion: 0, deleted: false, data: { name: 'legacy' }, createdAt: 'c', updatedAt: 'u' } });
    MIGRATIONS[0] = { goal: (x) => ({ title: x.name, currency: 'INR', targetMinor: '1' }) };
    const pulled = await h.call({ path: '/v1/sync/pull' });
    expect(pulled.body.changes[0]).toMatchObject({ schemaVersion: 1, data: { title: 'legacy' } });
    const created = await h.call({ method: 'POST', path: '/v1/account/export' });
    const page = await h.call({ path: created.body.downloadPath });
    expect(page.body.records[0]).toMatchObject({ schemaVersion: 1, data: { title: 'legacy' } });
  });
});
