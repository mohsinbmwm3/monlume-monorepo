import { DynamoDBDocumentClient, GetCommand, QueryCommand, TransactWriteCommand, UpdateCommand } from '@aws-sdk/lib-dynamodb';
import { DynamoDBClient } from '@aws-sdk/client-dynamodb';
import { mockClient } from 'aws-sdk-client-mock';
import { beforeEach, describe, expect, it } from 'vitest';
import { DynamoRepository } from '../../src/repositories/dynamodb.js';
import { ContentionError, IdempotencyExistsError, QuotaExceededError, VersionConflictError, type CommitInput } from '../../src/repositories/types.js';

/**
 * These tests verify request SHAPE and error mapping against a mocked client. They do NOT prove
 * DynamoDB semantics: DynamoDB Local was not available in this environment (see docs/ARCHITECTURE.md).
 */
const ddb = mockClient(DynamoDBDocumentClient);
const repo = new DynamoRepository(DynamoDBDocumentClient.from(new DynamoDBClient({ region: 'ap-south-1' })), { data: 'data-t', ops: 'ops-t' });
const SUB = 'test-alice-0001';

const input = (over: Partial<CommitInput> = {}): CommitInput => ({
  expectedVersion: 0, expectedRevision: 4, expectedEpoch: 1, mutationId: 'm1', requestHash: 'h', now: '2026-12-30T12:00:00.000Z',
  recordCountDelta: 1, maxRecords: 5000,
  record: { kind: 'goal', recordId: 'r1', version: 1, schemaVersion: 1, deleted: false, data: { name: 'g' }, createdAt: 'c', updatedAt: 'u' },
  ...over,
});
const cancelled = (codes: string[]) => Object.assign(new Error('cancelled'), { name: 'TransactionCanceledException', CancellationReasons: codes.map((Code) => ({ Code })) });

beforeEach(() => ddb.reset());

describe('DynamoRepository.commit', () => {
  it('sends one transaction of four distinct, tenant-scoped, conditional items', async () => {
    ddb.on(TransactWriteCommand).resolves({});
    const res = await repo.commit(SUB, input());
    expect(res).toMatchObject({ status: 'accepted', revision: 5, version: 1 });
    const items = ddb.commandCalls(TransactWriteCommand)[0]!.args[0].input.TransactItems!;
    expect(items).toHaveLength(4);
    const [rec, meta, chg, idem] = items as any[];
    expect(rec.Put.Item.PK).toBe(`USER#${SUB}`);
    expect(rec.Put.ConditionExpression).toBe('attribute_not_exists(PK)'); // create
    expect(meta.Update.Key).toEqual({ PK: `USER#${SUB}`, SK: 'META' });
    expect(meta.Update.ConditionExpression).toContain('revision = :er');
    expect(meta.Update.ConditionExpression).toContain('epoch = :ee');
    expect(meta.Update.ConditionExpression).toContain('syncState = :enabled');
    expect(meta.Update.ExpressionAttributeValues).toMatchObject({ ':er': 4, ':nr': 5, ':active': 'active' });
    expect(chg.Put.Item.SK).toBe('CHG#000000000005');
    expect(idem.Put.TableName).toBe('ops-t');
    expect(idem.Put.Item.SK).toBe('IDEM#m1');
    expect(idem.Put.Item.ttl).toBeGreaterThan(Date.parse('2026-12-30T12:00:00Z') / 1000);
    // distinct targets (DynamoDB rejects two actions on one item)
    const targets = items.map((i: any) => { const x = i.Put ?? i.Update; return `${x.TableName}|${x.Key?.SK ?? x.Item.SK}`; });
    expect(new Set(targets).size).toBe(4);
    // every key uses the verified subject
    expect(JSON.stringify(items)).not.toMatch(/USER#(?!test-alice-0001)/);
  });
  it('updates condition on the expected record version', async () => {
    ddb.on(TransactWriteCommand).resolves({});
    await repo.commit(SUB, input({ expectedVersion: 3, recordCountDelta: 0, record: { ...input().record, version: 4 } }));
    const rec = (ddb.commandCalls(TransactWriteCommand)[0]!.args[0].input.TransactItems![0] as any).Put;
    expect(rec.ConditionExpression).toBe('#v = :ev');
    expect(rec.ExpressionAttributeValues).toEqual({ ':ev': 3 });
  });
  it('maps cancellation reasons to domain errors', async () => {
    ddb.on(TransactWriteCommand).rejects(cancelled(['None', 'None', 'None', 'ConditionalCheckFailed']));
    await expect(repo.commit(SUB, input())).rejects.toBeInstanceOf(IdempotencyExistsError);
    ddb.on(TransactWriteCommand).rejects(cancelled(['ConditionalCheckFailed', 'None', 'None', 'None']));
    await expect(repo.commit(SUB, input())).rejects.toBeInstanceOf(VersionConflictError);
    const meta = { Item: { PK: 'p', SK: 'META', status: 'active', syncState: 'enabled', epoch: 1, revision: 9, recordCount: 1, minRetainedRevision: 0, createdAt: 'c', updatedAt: 'u' } };
    ddb.on(TransactWriteCommand).rejects(cancelled(['None', 'ConditionalCheckFailed', 'None', 'None']));
    ddb.on(GetCommand).resolves(meta);
    await expect(repo.commit(SUB, input())).rejects.toBeInstanceOf(ContentionError);
    ddb.on(GetCommand).resolves({ Item: { ...meta.Item, revision: 4, recordCount: 5000 } });
    await expect(repo.commit(SUB, input())).rejects.toBeInstanceOf(QuotaExceededError);
    ddb.on(GetCommand).resolves({ Item: { ...meta.Item, status: 'deletion_pending' } });
    await expect(repo.commit(SUB, input())).rejects.toBeInstanceOf(VersionConflictError);
  });
  it('rethrows unexpected errors', async () => {
    ddb.on(TransactWriteCommand).rejects(new Error('boom'));
    await expect(repo.commit(SUB, input())).rejects.toThrow('boom');
  });
});

describe('DynamoRepository reads', () => {
  it('uses strongly consistent reads and an ordered, tenant-scoped change query', async () => {
    ddb.on(QueryCommand).resolves({ Items: [{ revision: 6, kind: 'goal', recordId: 'r', version: 1, operation: 'upsert', data: {}, updatedAt: 'u' }] });
    ddb.on(GetCommand).resolves({});
    const changes = await repo.queryChanges(SUB, 5, 10);
    expect(changes[0]!.revision).toBe(6);
    const q = ddb.commandCalls(QueryCommand)[0]!.args[0].input;
    expect(q.ConsistentRead).toBe(true);
    expect(q.ScanIndexForward).toBe(true);
    expect(q.ExpressionAttributeValues).toEqual({ ':p': `USER#${SUB}`, ':lo': 'CHG#000000000006', ':hi': 'CHG#999999999999' });
    await repo.getRecord(SUB, 'goal', 'r1');
    await repo.getMeta(SUB);
    for (const c of ddb.commandCalls(GetCommand)) expect(c.args[0].input.ConsistentRead).toBe(true);
  });
  it('listRecords follows pagination and only reads REC# items', async () => {
    const item = (id: string) => ({ kind: 'goal', recordId: id, version: 1, deleted: false, data: {}, revision: 1, createdAt: 'c', updatedAt: 'u' });
    ddb.on(QueryCommand).resolvesOnce({ Items: [item('a')], LastEvaluatedKey: { PK: 'x', SK: 'y' } }).resolvesOnce({ Items: [item('b')] });
    const all = await repo.listRecords(SUB);
    expect(all.map((r) => r.recordId)).toEqual(['a', 'b']);
    expect(ddb.commandCalls(QueryCommand)[1]!.args[0].input.ExclusiveStartKey).toEqual({ PK: 'x', SK: 'y' });
    expect(ddb.commandCalls(QueryCommand)[0]!.args[0].input.ExpressionAttributeValues).toEqual({ ':p': `USER#${SUB}`, ':r': 'REC#' });
  });
  it('scheduling deletion is conditional on an active account (never creates one) and indexes the job', async () => {
    ddb.on(UpdateCommand).resolves({});
    await repo.scheduleAccountDeletion(SUB, '2026-12-30T12:00:00.000Z');
    const u = ddb.commandCalls(UpdateCommand)[0]!.args[0].input;
    expect(u.ConditionExpression).toContain('attribute_exists(PK)');
    expect(u.ConditionExpression).toContain('#s = :active');
    expect(u.ExpressionAttributeValues).toMatchObject({ ':due': 'PURGE#DUE', ':sk': `2026-12-30T12:00:00.000Z#${SUB}` });
  });
});
