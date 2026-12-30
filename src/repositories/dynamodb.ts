import {
  BatchWriteCommand,
  GetCommand,
  PutCommand,
  QueryCommand,
  TransactWriteCommand,
  UpdateCommand,
  type DynamoDBDocumentClient,
} from '@aws-sdk/lib-dynamodb';
import type { RecordKind } from '../sync/schemas.js';
import {
  ContentionError,
  IdempotencyExistsError,
  QuotaExceededError,
  VersionConflictError,
  type AccountStatus,
  type ChangeEvent,
  type CommitInput,
  type IdempotencyItem,
  type MutationResultRecord,
  type RateLimiter,
  type Repository,
  type StoredRecord,
  type TenantMeta,
} from './types.js';

/**
 * DynamoDB single-table layout (data table), partition key = tenant:
 *   PK=USER#<sub>  SK=META | REC#<kind>#<id> | CHG#<12-digit revision>
 * Operational table (short-lived, TTL): PK=USER#<sub> SK=IDEM#<mutationId> | RATE#<window>
 * The partition key is always derived from the verified subject passed by the caller.
 */
export interface Tables {
  data: string;
  ops: string;
}

const pk = (sub: string) => `USER#${sub}`;
const recSk = (kind: RecordKind, id: string) => `REC#${kind}#${id}`;
const chgSk = (rev: number) => `CHG#${rev.toString().padStart(12, '0')}`;
export const IDEMPOTENCY_TTL_SECONDS = 90 * 24 * 3600;

const isCancelled = (e: unknown): e is { name: string; CancellationReasons?: { Code?: string }[] } =>
  typeof e === 'object' && e !== null && (e as { name?: string }).name === 'TransactionCanceledException';
const isConditionFailed = (e: unknown) => typeof e === 'object' && e !== null && (e as { name?: string }).name === 'ConditionalCheckFailedException';

export class DynamoRepository implements Repository {
  constructor(private readonly db: DynamoDBDocumentClient, private readonly t: Tables) {}

  async getMeta(subject: string): Promise<TenantMeta | null> {
    const r = await this.db.send(new GetCommand({ TableName: this.t.data, Key: { PK: pk(subject), SK: 'META' }, ConsistentRead: true }));
    return r.Item ? toMeta(r.Item) : null;
  }

  async createMeta(subject: string, now: string): Promise<TenantMeta> {
    const item = { PK: pk(subject), SK: 'META', status: 'active', revision: 0, recordCount: 0, minRetainedRevision: 0, createdAt: now, updatedAt: now };
    try {
      await this.db.send(new PutCommand({ TableName: this.t.data, Item: item, ConditionExpression: 'attribute_not_exists(PK)' }));
      return toMeta(item);
    } catch (e) {
      if (!isConditionFailed(e)) throw e;
      const existing = await this.getMeta(subject);
      if (!existing) throw e;
      return existing;
    }
  }

  async setStatus(subject: string, status: AccountStatus, now: string): Promise<void> {
    await this.db.send(new UpdateCommand({
      TableName: this.t.data, Key: { PK: pk(subject), SK: 'META' },
      UpdateExpression: 'SET #s = :s, updatedAt = :n', ConditionExpression: 'attribute_exists(PK)',
      ExpressionAttributeNames: { '#s': 'status' }, ExpressionAttributeValues: { ':s': status, ':n': now },
    }));
  }

  async getRecord(subject: string, kind: RecordKind, recordId: string): Promise<StoredRecord | null> {
    const r = await this.db.send(new GetCommand({ TableName: this.t.data, Key: { PK: pk(subject), SK: recSk(kind, recordId) }, ConsistentRead: true }));
    return r.Item ? toRecord(r.Item) : null;
  }

  async getIdempotency(subject: string, mutationId: string): Promise<IdempotencyItem | null> {
    const r = await this.db.send(new GetCommand({ TableName: this.t.ops, Key: { PK: pk(subject), SK: `IDEM#${mutationId}` }, ConsistentRead: true }));
    if (!r.Item) return null;
    return { mutationId, requestHash: r.Item.requestHash as string, result: r.Item.result as MutationResultRecord, createdAt: r.Item.createdAt as string };
  }

  async commit(subject: string, i: CommitInput): Promise<MutationResultRecord> {
    const revision = i.expectedRevision + 1;
    const rec = i.record;
    const result: MutationResultRecord = { status: 'accepted', mutationId: i.mutationId, kind: rec.kind, recordId: rec.recordId, version: rec.version, revision };
    const ttl = Math.floor(Date.parse(i.now) / 1000) + IDEMPOTENCY_TTL_SECONDS;
    const recordItem = { PK: pk(subject), SK: recSk(rec.kind, rec.recordId), ...rec, revision };
    try {
      await this.db.send(new TransactWriteCommand({
        TransactItems: [
          { Put: { TableName: this.t.data, Item: recordItem,
              ...(i.expectedVersion === 0
                ? { ConditionExpression: 'attribute_not_exists(PK)' }
                : { ConditionExpression: '#v = :ev', ExpressionAttributeNames: { '#v': 'version' }, ExpressionAttributeValues: { ':ev': i.expectedVersion } }) } },
          { Update: { TableName: this.t.data, Key: { PK: pk(subject), SK: 'META' },
              UpdateExpression: 'SET revision = :nr, recordCount = recordCount + :d, updatedAt = :n',
              ConditionExpression: '#s = :active AND revision = :er AND recordCount <= :cap',
              ExpressionAttributeNames: { '#s': 'status' },
              ExpressionAttributeValues: { ':nr': revision, ':d': i.recordCountDelta, ':n': i.now, ':active': 'active', ':er': i.expectedRevision, ':cap': i.maxRecords - i.recordCountDelta } } },
          { Put: { TableName: this.t.data,
              Item: { PK: pk(subject), SK: chgSk(revision), revision, kind: rec.kind, recordId: rec.recordId, version: rec.version,
                operation: rec.deleted ? 'delete' : 'upsert', data: rec.data, updatedAt: rec.updatedAt },
              ConditionExpression: 'attribute_not_exists(PK)' } },
          { Put: { TableName: this.t.ops,
              Item: { PK: pk(subject), SK: `IDEM#${i.mutationId}`, requestHash: i.requestHash, result, createdAt: i.now, ttl },
              ConditionExpression: 'attribute_not_exists(PK)' } },
        ],
      }));
      return result;
    } catch (e) {
      if (!isCancelled(e)) throw e;
      const codes = (e.CancellationReasons ?? []).map((r) => r.Code);
      if (codes[3] === 'ConditionalCheckFailed') throw new IdempotencyExistsError();
      if (codes[0] === 'ConditionalCheckFailed') throw new VersionConflictError();
      if (codes[1] === 'ConditionalCheckFailed' || codes[2] === 'ConditionalCheckFailed') {
        const meta = await this.getMeta(subject);
        if (!meta || meta.status !== 'active') throw new VersionConflictError('tenant inactive');
        if (meta.revision === i.expectedRevision && meta.recordCount + i.recordCountDelta > i.maxRecords) throw new QuotaExceededError();
        throw new ContentionError();
      }
      throw e;
    }
  }

  async queryChanges(subject: string, after: number, limit: number): Promise<ChangeEvent[]> {
    const out: ChangeEvent[] = [];
    let startKey: Record<string, unknown> | undefined;
    do {
      const r = await this.db.send(new QueryCommand({
        TableName: this.t.data, ConsistentRead: true, ScanIndexForward: true, Limit: limit - out.length,
        KeyConditionExpression: 'PK = :p AND SK BETWEEN :lo AND :hi',
        ExpressionAttributeValues: { ':p': pk(subject), ':lo': chgSk(after + 1), ':hi': chgSk(999_999_999_999) },
        ...(startKey ? { ExclusiveStartKey: startKey } : {}),
      }));
      for (const it of r.Items ?? []) out.push({ revision: it.revision as number, kind: it.kind as RecordKind, recordId: it.recordId as string, version: it.version as number, operation: it.operation as 'upsert' | 'delete', data: (it.data ?? null) as Record<string, unknown> | null, updatedAt: it.updatedAt as string });
      startKey = r.LastEvaluatedKey;
    } while (startKey && out.length < limit);
    return out;
  }

  async listRecords(subject: string): Promise<StoredRecord[]> {
    const out: StoredRecord[] = [];
    let startKey: Record<string, unknown> | undefined;
    do {
      const r = await this.db.send(new QueryCommand({
        TableName: this.t.data, ConsistentRead: true,
        KeyConditionExpression: 'PK = :p AND begins_with(SK, :r)',
        ExpressionAttributeValues: { ':p': pk(subject), ':r': 'REC#' },
        ...(startKey ? { ExclusiveStartKey: startKey } : {}),
      }));
      for (const it of r.Items ?? []) out.push(toRecord(it));
      startKey = r.LastEvaluatedKey;
    } while (startKey);
    return out;
  }

  async purgeTenant(subject: string, now: string): Promise<void> {
    for (const table of [this.t.data, this.t.ops]) {
      let startKey: Record<string, unknown> | undefined;
      do {
        const r = await this.db.send(new QueryCommand({
          TableName: table, ConsistentRead: true, ProjectionExpression: 'PK, SK',
          KeyConditionExpression: 'PK = :p', ExpressionAttributeValues: { ':p': pk(subject) },
          ...(startKey ? { ExclusiveStartKey: startKey } : {}),
        }));
        const keys = (r.Items ?? []).filter((it) => it.SK !== 'META').map((it) => ({ PK: it.PK as string, SK: it.SK as string }));
        for (let n = 0; n < keys.length; n += 25) {
          await this.db.send(new BatchWriteCommand({ RequestItems: { [table]: keys.slice(n, n + 25).map((Key) => ({ DeleteRequest: { Key } })) } }));
        }
        startKey = r.LastEvaluatedKey;
      } while (startKey);
    }
    await this.db.send(new UpdateCommand({
      TableName: this.t.data, Key: { PK: pk(subject), SK: 'META' },
      UpdateExpression: 'SET #s = :d, revision = :z, recordCount = :z, minRetainedRevision = :z, updatedAt = :n',
      ExpressionAttributeNames: { '#s': 'status' }, ExpressionAttributeValues: { ':d': 'deleted', ':z': 0, ':n': now },
    }));
  }
}

export class DynamoRateLimiter implements RateLimiter {
  constructor(private readonly db: DynamoDBDocumentClient, private readonly table: string, private readonly now: () => Date) {}
  async allow(subject: string, windowKey: string, limit: number): Promise<boolean> {
    const r = await this.db.send(new UpdateCommand({
      TableName: this.table, Key: { PK: pk(subject), SK: `RATE#${windowKey}` },
      UpdateExpression: 'ADD hits :one SET #t = :ttl', ExpressionAttributeNames: { '#t': 'ttl' },
      ExpressionAttributeValues: { ':one': 1, ':ttl': Math.floor(this.now().getTime() / 1000) + 300 },
      ReturnValues: 'UPDATED_NEW',
    }));
    return Number(r.Attributes?.hits ?? 0) <= limit;
  }
}

function toMeta(i: Record<string, unknown>): TenantMeta {
  return { status: i.status as AccountStatus, revision: i.revision as number, recordCount: i.recordCount as number, minRetainedRevision: i.minRetainedRevision as number, createdAt: i.createdAt as string, updatedAt: i.updatedAt as string };
}
function toRecord(i: Record<string, unknown>): StoredRecord {
  return { kind: i.kind as RecordKind, recordId: i.recordId as string, version: i.version as number, deleted: i.deleted as boolean, data: (i.data ?? null) as Record<string, unknown> | null, revision: i.revision as number, createdAt: i.createdAt as string, updatedAt: i.updatedAt as string };
}
