import { describe, expect, it } from 'vitest';
import { DynamoRateLimiter } from '../../src/repositories/dynamodb.js';
import { ContentionError, IdempotencyExistsError, QuotaExceededError, VersionConflictError } from '../../src/repositories/types.js';
import type { CommitInput, Repository } from '../../src/repositories/types.js';
import { DDB_ENDPOINT, OPS_TABLE, dynamoClient, testRepository } from '../ddb/setup.js';

/**
 * Repository-level checks that only mean something against a real DynamoDB-compatible endpoint
 * (DynamoDB Local or moto). They are skipped when MONLUME_TEST_DYNAMODB_ENDPOINT is not set.
 */
const NOW = '2026-12-30T12:00:00.000Z';
let seq = 0;
const uniq = () => `t${Date.now().toString(36)}${(seq++).toString(36)}`;

function input(over: Partial<CommitInput> & { recordId: string; mutationId: string }): CommitInput {
  const { recordId, mutationId, ...rest } = over;
  return {
    expectedVersion: 0, expectedRevision: 0, expectedEpoch: 1, mutationId, requestHash: `h-${mutationId}`, now: NOW,
    recordCountDelta: 1, maxRecords: 1000,
    record: { kind: 'goal', recordId, version: 1, schemaVersion: 1, deleted: false, data: { title: recordId }, createdAt: NOW, updatedAt: NOW },
    ...rest,
  };
}

async function tenant(repo: Repository) {
  const sub = uniq();
  await repo.createMeta(sub, NOW);
  await repo.setConsent(sub, 'enabled', 1, NOW);
  return sub;
}

describe.runIf(DDB_ENDPOINT)('DynamoRepository against a DynamoDB-compatible endpoint', () => {
  const repo = testRepository()!;

  it('concurrent commits from the same revision: exactly one wins, the rest see ContentionError', async () => {
    const sub = await tenant(repo);
    const results = await Promise.allSettled(Array.from({ length: 8 }, (_, i) => repo.commit(sub, input({ recordId: `g${i}`, mutationId: `m${i}` }))));
    expect(results.filter((r) => r.status === 'fulfilled')).toHaveLength(1);
    for (const r of results) if (r.status === 'rejected') expect(r.reason).toBeInstanceOf(ContentionError);
    const meta = await repo.getMeta(sub);
    expect(meta?.revision).toBe(1);
    expect(meta?.recordCount).toBe(1);
    expect((await repo.queryChanges(sub, 0, 100)).map((c) => c.revision)).toEqual([1]);
  });

  it('a failed transaction writes nothing (record, change log and idempotency item roll back together)', async () => {
    const sub = await tenant(repo);
    await repo.commit(sub, input({ recordId: 'a', mutationId: 'm1' }));
    // Stale revision: conditions on META fail, so the new record and idempotency row must not exist.
    await expect(repo.commit(sub, input({ recordId: 'b', mutationId: 'm2', expectedRevision: 0 }))).rejects.toBeInstanceOf(ContentionError);
    expect(await repo.getRecord(sub, 'goal', 'b')).toBeNull();
    expect(await repo.getIdempotency(sub, 'm2')).toBeNull();
    expect((await repo.getMeta(sub))?.revision).toBe(1);
  });

  it('maps cancellation reasons: version conflict, idempotency reuse, quota, epoch', async () => {
    const sub = await tenant(repo);
    await repo.commit(sub, input({ recordId: 'a', mutationId: 'm1' }));
    await expect(repo.commit(sub, input({ recordId: 'a', mutationId: 'm2', expectedRevision: 1, expectedVersion: 0 }))).rejects.toBeInstanceOf(VersionConflictError);
    await expect(repo.commit(sub, input({ recordId: 'c', mutationId: 'm1', expectedRevision: 1 }))).rejects.toBeInstanceOf(IdempotencyExistsError);
    await expect(repo.commit(sub, input({ recordId: 'd', mutationId: 'm3', expectedRevision: 1, maxRecords: 1 }))).rejects.toBeInstanceOf(QuotaExceededError);
    await expect(repo.commit(sub, input({ recordId: 'e', mutationId: 'm4', expectedRevision: 1, expectedEpoch: 7 }))).rejects.toBeInstanceOf(ContentionError);
  });

  it('stores the idempotency item with the original result', async () => {
    const sub = await tenant(repo);
    const r = await repo.commit(sub, input({ recordId: 'a', mutationId: 'mid' }));
    const idem = await repo.getIdempotency(sub, 'mid');
    expect(idem?.result).toEqual(r);
    expect(idem?.requestHash).toBe('h-mid');
  });

  it('isolates tenants, including subjects that are prefixes of each other', async () => {
    const base = uniq();
    const [a, a1] = [base, `${base}1`];
    for (const s of [a, a1]) { await repo.createMeta(s, NOW); await repo.setConsent(s, 'enabled', 1, NOW); }
    await repo.commit(a, input({ recordId: 'x', mutationId: 'm1' }));
    await repo.commit(a1, input({ recordId: 'y', mutationId: 'm1' }));
    expect((await repo.listRecords(a)).map((r) => r.recordId)).toEqual(['x']);
    expect((await repo.listRecords(a1)).map((r) => r.recordId)).toEqual(['y']);
    expect(await repo.getRecord(a, 'goal', 'y')).toBeNull();
    expect((await repo.queryChanges(a, 0, 50)).map((c) => c.recordId)).toEqual(['x']);
    expect(await repo.getIdempotency(a1, 'm1')).not.toBeNull();
    await repo.scheduleAccountDeletion(a, NOW);
    await repo.purgeAccount(a, NOW);
    expect((await repo.listRecords(a1)).map((r) => r.recordId)).toEqual(['y']);
  });

  it('paginates change log and records beyond one DynamoDB page', async () => {
    const sub = await tenant(repo);
    for (let i = 0; i < 130; i++) await repo.commit(sub, input({ recordId: `g${String(i).padStart(3, '0')}`, mutationId: `m${i}`, expectedRevision: i }));
    const changes = await repo.queryChanges(sub, 0, 130);
    expect(changes.map((c) => c.revision)).toEqual(Array.from({ length: 130 }, (_, i) => i + 1));
    expect((await repo.queryChanges(sub, 100, 500)).length).toBe(30);
    const seen: string[] = [];
    let after: string | null = null;
    do {
      const page: Awaited<ReturnType<Repository['listRecordsPage']>> = await repo.listRecordsPage(sub, after, 50);
      seen.push(...page.records.map((r) => r.recordId));
      after = page.lastKey;
    } while (after);
    expect(seen).toHaveLength(130);
    expect(new Set(seen).size).toBe(130);
    expect([...seen].sort()).toEqual(seen);
    expect(await repo.listRecords(sub)).toHaveLength(130);
  }, 120_000);

  it('keeps tombstones in order and flags them deleted without data', async () => {
    const sub = await tenant(repo);
    await repo.commit(sub, input({ recordId: 'a', mutationId: 'm1' }));
    await repo.commit(sub, input({
      recordId: 'a', mutationId: 'm2', expectedRevision: 1, expectedVersion: 1, recordCountDelta: 0,
      record: { kind: 'goal', recordId: 'a', version: 2, schemaVersion: 1, deleted: true, data: null, createdAt: NOW, updatedAt: NOW },
    }));
    const rec = await repo.getRecord(sub, 'goal', 'a');
    expect(rec).toMatchObject({ deleted: true, data: null, version: 2, revision: 2 });
    const ch = await repo.queryChanges(sub, 0, 10);
    expect(ch.map((c) => [c.revision, c.operation])).toEqual([[1, 'upsert'], [2, 'delete']]);
  });

  it('purges more than 25 items per batch, is idempotent, and leaves only a deleted marker', async () => {
    const sub = await tenant(repo);
    for (let i = 0; i < 40; i++) await repo.commit(sub, input({ recordId: `g${i}`, mutationId: `m${i}`, expectedRevision: i }));
    await repo.scheduleAccountDeletion(sub, NOW);
    expect((await repo.getMeta(sub))?.status).toBe('deletion_pending');
    await repo.purgeAccount(sub, NOW);
    await repo.purgeAccount(sub, NOW);
    expect(await repo.listRecords(sub)).toEqual([]);
    expect(await repo.queryChanges(sub, 0, 100)).toEqual([]);
    expect(await repo.getIdempotency(sub, 'm0')).toBeNull();
    expect((await repo.getMeta(sub))?.status).toBe('deleted');
  }, 120_000);

  it('cloud wipe bumps the epoch, removes data and keeps the account', async () => {
    const sub = await tenant(repo);
    await repo.commit(sub, input({ recordId: 'a', mutationId: 'm1' }));
    await repo.scheduleCloudWipe(sub, NOW);
    await repo.wipeCloudData(sub, NOW);
    const meta = await repo.getMeta(sub);
    expect(meta).toMatchObject({ status: 'active', epoch: 2, recordCount: 0, syncState: 'disabled' });
    expect(await repo.listRecords(sub)).toEqual([]);
  });

  it('finds due purge jobs through the sparse index and not-due or other jobs are excluded', async () => {
    const due = await tenant(repo);
    const later = await tenant(repo);
    await repo.scheduleAccountDeletion(due, NOW);
    await repo.scheduleAccountDeletion(later, NOW);
    await repo.recordPurgeAttempt(later, { attempts: 1, nextAttemptAt: '2027-01-01T00:00:00.000Z', failed: false, lastErrorClass: 'Error' }, NOW);
    const found = await repo.listDuePurges(NOW, 500);
    expect(found).toContain(due);
    expect(found).not.toContain(later);
    await repo.recordPurgeAttempt(due, { attempts: 8, nextAttemptAt: NOW, failed: true, lastErrorClass: 'Error' }, NOW);
    expect(await repo.listDuePurges(NOW, 500)).not.toContain(due);
  });

  it('rate limiter counts atomically under concurrency', async () => {
    const limiter = new DynamoRateLimiter(dynamoClient(), OPS_TABLE, () => new Date());
    const sub = uniq();
    const out = await Promise.all(Array.from({ length: 10 }, () => limiter.allow(sub, 'export#day', 3, 3600)));
    expect(out.filter(Boolean)).toHaveLength(3);
  });
});
