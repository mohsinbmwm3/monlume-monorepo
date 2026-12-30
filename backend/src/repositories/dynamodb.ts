import {
  BatchWriteCommand, GetCommand, PutCommand, QueryCommand, TransactWriteCommand, UpdateCommand, type DynamoDBDocumentClient,
} from '@aws-sdk/lib-dynamodb';
import type { RecordKind } from '../sync/schemas.js';
import {
  ContentionError, IdempotencyExistsError, QuotaExceededError, VersionConflictError,
  type ChangeEvent, type CommitInput, type ExportJob, type IdempotencyItem, type MutationResultRecord, type PurgeJob,
  type RateLimiter, type Repository, type StoredRecord, type SyncState, type TenantMeta,
} from './types.js';

/**
 * DynamoDB single-table layout (data table), partition key = tenant:
 *   PK=USER#<sub>  SK=META | REC#<kind>#<id> | CHG#<12-digit revision>
 *   META carries GSI1PK=PURGE#DUE / GSI1SK=<nextAttemptAt>#<sub> only while a purge job is scheduled (sparse index).
 * Operational table (short-lived, TTL): PK=USER#<sub> SK=IDEM#<mutationId> | RATE#<window> | EXPORT#<id>
 * The partition key is always derived from the verified subject passed by the caller.
 */
export interface Tables {
  data: string;
  ops: string;
}

export const GSI_DUE = 'gsi1';
const DUE = 'PURGE#DUE';
const pk = (sub: string) => `USER#${sub}`;
const recSk = (kind: RecordKind, id: string) => `REC#${kind}#${id}`;
const chgSk = (rev: number) => `CHG#${rev.toString().padStart(12, '0')}`;
export const IDEMPOTENCY_TTL_SECONDS = 90 * 24 * 3600;

type Item = Record<string, unknown>;
const errName = (e: unknown) => (typeof e === 'object' && e !== null ? (e as { name?: string }).name : undefined);
const isCancelled = (e: unknown): e is { name: string; CancellationReasons?: { Code?: string }[] } => errName(e) === 'TransactionCanceledException';
const isConditionFailed = (e: unknown) => errName(e) === 'ConditionalCheckFailedException';

export class DynamoRepository implements Repository {
  constructor(private readonly db: DynamoDBDocumentClient, private readonly t: Tables) {}

  async getMeta(subject: string): Promise<TenantMeta | null> {
    const r = await this.db.send(new GetCommand({ TableName: this.t.data, Key: { PK: pk(subject), SK: 'META' }, ConsistentRead: true }));
    return r.Item ? toMeta(r.Item) : null;
  }

  async createMeta(subject: string, now: string): Promise<TenantMeta> {
    const item = { PK: pk(subject), SK: 'META', status: 'active', revision: 0, epoch: 1, recordCount: 0, minRetainedRevision: 0, syncState: 'not_enrolled', consentVersion: null, consentUpdatedAt: null, createdAt: now, updatedAt: now };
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

  async setConsent(subject: string, state: SyncState, consentVersion: number, now: string): Promise<void> {
    try {
      await this.db.send(new UpdateCommand({
        TableName: this.t.data, Key: { PK: pk(subject), SK: 'META' },
        UpdateExpression: 'SET syncState = :s, consentVersion = :v, consentUpdatedAt = :n, updatedAt = :n',
        ConditionExpression: '#st = :active', ExpressionAttributeNames: { '#st': 'status' },
        ExpressionAttributeValues: { ':s': state, ':v': consentVersion, ':n': now, ':active': 'active' },
      }));
    } catch (e) {
      if (!isConditionFailed(e)) throw e; // frozen/deleted accounts keep their state
    }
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
              ConditionExpression: '#s = :active AND syncState = :enabled AND revision = :er AND epoch = :ee AND recordCount <= :cap',
              ExpressionAttributeNames: { '#s': 'status' },
              ExpressionAttributeValues: { ':nr': revision, ':d': i.recordCountDelta, ':n': i.now, ':active': 'active', ':enabled': 'enabled', ':er': i.expectedRevision, ':ee': i.expectedEpoch, ':cap': i.maxRecords - i.recordCountDelta } } },
          { Put: { TableName: this.t.data,
              Item: { PK: pk(subject), SK: chgSk(revision), revision, kind: rec.kind, recordId: rec.recordId, version: rec.version, schemaVersion: rec.schemaVersion, operation: rec.deleted ? 'delete' : 'upsert', data: rec.data, updatedAt: rec.updatedAt },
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
        if (!meta || meta.status !== 'active' || meta.syncState !== 'enabled') throw new VersionConflictError('tenant inactive');
        if (meta.revision === i.expectedRevision && meta.epoch === i.expectedEpoch && meta.recordCount + i.recordCountDelta > i.maxRecords) throw new QuotaExceededError();
        throw new ContentionError();
      }
      throw e;
    }
  }

  async queryChanges(subject: string, after: number, limit: number): Promise<ChangeEvent[]> {
    const out: ChangeEvent[] = [];
    let startKey: Item | undefined;
    do {
      const r = await this.db.send(new QueryCommand({
        TableName: this.t.data, ConsistentRead: true, ScanIndexForward: true, Limit: limit - out.length,
        KeyConditionExpression: 'PK = :p AND SK BETWEEN :lo AND :hi',
        ExpressionAttributeValues: { ':p': pk(subject), ':lo': chgSk(after + 1), ':hi': chgSk(999_999_999_999) },
        ...(startKey ? { ExclusiveStartKey: startKey } : {}),
      }));
      for (const it of r.Items ?? []) out.push({ revision: it.revision as number, kind: it.kind as RecordKind, recordId: it.recordId as string, version: it.version as number, schemaVersion: (it.schemaVersion as number | undefined) ?? 1, operation: it.operation as 'upsert' | 'delete', data: (it.data ?? null) as Record<string, unknown> | null, updatedAt: it.updatedAt as string });
      startKey = r.LastEvaluatedKey;
    } while (startKey && out.length < limit);
    return out;
  }

  private async queryAll(subject: string, prefix: string): Promise<StoredRecord[]> {
    const out: StoredRecord[] = [];
    let startKey: Item | undefined;
    do {
      const r = await this.db.send(new QueryCommand({
        TableName: this.t.data, ConsistentRead: true, KeyConditionExpression: 'PK = :p AND begins_with(SK, :r)',
        ExpressionAttributeValues: { ':p': pk(subject), ':r': prefix }, ...(startKey ? { ExclusiveStartKey: startKey } : {}),
      }));
      for (const it of r.Items ?? []) out.push(toRecord(it));
      startKey = r.LastEvaluatedKey;
    } while (startKey);
    return out;
  }

  listRecords(subject: string): Promise<StoredRecord[]> {
    return this.queryAll(subject, 'REC#');
  }

  listRecordsOfKind(subject: string, kind: RecordKind): Promise<StoredRecord[]> {
    return this.queryAll(subject, `REC#${kind}#`);
  }

  async listRecordsPage(subject: string, after: string | null, limit: number): Promise<{ records: StoredRecord[]; lastKey: string | null }> {
    const items: Item[] = [];
    let startKey: Item | undefined = after === null ? undefined : { PK: pk(subject), SK: after };
    do {
      const r = await this.db.send(new QueryCommand({
        TableName: this.t.data, ConsistentRead: true, Limit: limit + 1 - items.length,
        KeyConditionExpression: 'PK = :p AND begins_with(SK, :r)', ExpressionAttributeValues: { ':p': pk(subject), ':r': 'REC#' },
        ...(startKey ? { ExclusiveStartKey: startKey } : {}),
      }));
      items.push(...(r.Items ?? []));
      startKey = r.LastEvaluatedKey;
    } while (startKey && items.length < limit + 1);
    const more = items.length > limit;
    const page = items.slice(0, limit);
    return { records: page.map(toRecord), lastKey: more ? (page[page.length - 1]!.SK as string) : null };
  }

  async scheduleAccountDeletion(subject: string, now: string): Promise<void> {
    await this.schedule(subject, now, 'account', '#s = :active');
  }

  async scheduleCloudWipe(subject: string, now: string): Promise<void> {
    await this.schedule(subject, now, 'cloudData', '#s = :active AND attribute_not_exists(purge)', 'syncState = :disabled, ');
  }

  private async schedule(subject: string, now: string, kind: 'account' | 'cloudData', cond: string, extraSet = ''): Promise<void> {
    const job: PurgeJob = { kind, attempts: 0, nextAttemptAt: now, failed: false, requestedAt: now };
    try {
      await this.db.send(new UpdateCommand({
        TableName: this.t.data, Key: { PK: pk(subject), SK: 'META' },
        UpdateExpression: `SET ${extraSet}${kind === 'account' ? '#s = :pending, ' : ''}purge = :job, GSI1PK = :due, GSI1SK = :sk, updatedAt = :n`,
        ConditionExpression: `attribute_exists(PK) AND ${cond}`,
        ExpressionAttributeNames: { '#s': 'status' },
        ExpressionAttributeValues: { ':active': 'active', ':job': job, ':due': DUE, ':sk': `${now}#${subject}`, ':n': now, ...(kind === 'account' ? { ':pending': 'deletion_pending' } : { ':disabled': 'disabled' }) },
      }));
    } catch (e) {
      if (!isConditionFailed(e)) throw e; // already scheduled / frozen / deleted: idempotent no-op
    }
  }

  async listDuePurges(now: string, limit: number): Promise<string[]> {
    const r = await this.db.send(new QueryCommand({
      TableName: this.t.data, IndexName: GSI_DUE, Limit: limit,
      KeyConditionExpression: 'GSI1PK = :d AND GSI1SK <= :hi',
      ExpressionAttributeValues: { ':d': DUE, ':hi': `${now}~` },
    }));
    return (r.Items ?? []).map((it) => (it.PK as string).slice('USER#'.length));
  }

  async recordPurgeAttempt(subject: string, job: Pick<PurgeJob, 'attempts' | 'nextAttemptAt' | 'failed' | 'lastErrorClass'>, now: string): Promise<void> {
    try {
      await this.db.send(new UpdateCommand({
        TableName: this.t.data, Key: { PK: pk(subject), SK: 'META' },
        UpdateExpression: `SET purge.attempts = :a, purge.nextAttemptAt = :na, purge.failed = :f, purge.lastErrorClass = :ec, updatedAt = :n${job.failed ? ' REMOVE GSI1PK, GSI1SK' : ', GSI1SK = :sk'}`,
        ConditionExpression: 'attribute_exists(purge)',
        ExpressionAttributeValues: { ':a': job.attempts, ':na': job.nextAttemptAt, ':f': job.failed, ':ec': job.lastErrorClass ?? 'unknown', ':n': now, ...(job.failed ? {} : { ':sk': `${job.nextAttemptAt}#${subject}` }) },
      }));
    } catch (e) {
      if (!isConditionFailed(e)) throw e;
    }
  }

  /** Deletes every item under the tenant partition except META, in both tables, retrying unprocessed batch items. */
  private async deleteTenantItems(subject: string): Promise<void> {
    for (const table of [this.t.data, this.t.ops]) {
      let startKey: Item | undefined;
      do {
        const r = await this.db.send(new QueryCommand({
          TableName: table, ConsistentRead: true, ProjectionExpression: 'PK, SK',
          KeyConditionExpression: 'PK = :p', ExpressionAttributeValues: { ':p': pk(subject) }, ...(startKey ? { ExclusiveStartKey: startKey } : {}),
        }));
        const keys = (r.Items ?? []).filter((it) => it.SK !== 'META').map((it) => ({ PK: it.PK as string, SK: it.SK as string }));
        for (let n = 0; n < keys.length; n += 25) await this.batchDelete(table, keys.slice(n, n + 25));
        startKey = r.LastEvaluatedKey;
      } while (startKey);
    }
  }

  private async batchDelete(table: string, keys: { PK: string; SK: string }[]): Promise<void> {
    type Req = { DeleteRequest: { Key: { PK: string; SK: string } } };
    let pending: Record<string, Req[]> = { [table]: keys.map((Key) => ({ DeleteRequest: { Key } })) };
    for (let attempt = 0; Object.keys(pending).length > 0; attempt++) {
      if (attempt >= 6) throw new Error('UnprocessedItems persisted');
      if (attempt > 0) await new Promise((res) => setTimeout(res, Math.min(50 * 2 ** attempt, 1000)));
      const out = await this.db.send(new BatchWriteCommand({ RequestItems: pending }));
      pending = (out.UnprocessedItems ?? {}) as Record<string, Req[]>;
    }
  }

  async purgeAccount(subject: string, now: string): Promise<void> {
    await this.deleteTenantItems(subject);
    await this.db.send(new UpdateCommand({
      TableName: this.t.data, Key: { PK: pk(subject), SK: 'META' },
      UpdateExpression: 'SET #s = :d, revision = :z, recordCount = :z, minRetainedRevision = :z, syncState = :disabled, updatedAt = :n REMOVE purge, GSI1PK, GSI1SK',
      ConditionExpression: 'attribute_exists(PK)',
      ExpressionAttributeNames: { '#s': 'status' }, ExpressionAttributeValues: { ':d': 'deleted', ':z': 0, ':disabled': 'disabled', ':n': now },
    }));
  }

  async wipeCloudData(subject: string, now: string): Promise<void> {
    await this.deleteTenantItems(subject);
    await this.db.send(new UpdateCommand({
      TableName: this.t.data, Key: { PK: pk(subject), SK: 'META' },
      UpdateExpression: 'SET revision = :z, recordCount = :z, minRetainedRevision = :z, epoch = epoch + :one, syncState = :disabled, updatedAt = :n REMOVE purge, GSI1PK, GSI1SK',
      ConditionExpression: 'attribute_exists(purge)', // makes a repeated run a no-op instead of bumping the epoch twice
      ExpressionAttributeValues: { ':z': 0, ':one': 1, ':disabled': 'disabled', ':n': now },
    })).catch((e: unknown) => {
      if (!isConditionFailed(e)) throw e;
    });
  }

  async putExportJob(subject: string, job: ExportJob): Promise<void> {
    await this.db.send(new PutCommand({ TableName: this.t.ops, Item: { PK: pk(subject), SK: `EXPORT#${job.exportId}`, ...job, ttl: Math.floor(Date.parse(job.expiresAt) / 1000) + 3600 } }));
  }

  async getExportJob(subject: string, exportId: string): Promise<ExportJob | null> {
    const r = await this.db.send(new GetCommand({ TableName: this.t.ops, Key: { PK: pk(subject), SK: `EXPORT#${exportId}` }, ConsistentRead: true }));
    if (!r.Item) return null;
    const { exportId: id, createdAt, expiresAt, revisionAtCreation, recordCount, schemaVersion } = r.Item as unknown as ExportJob;
    return { exportId: id, createdAt, expiresAt, revisionAtCreation, recordCount, schemaVersion };
  }
}

export class DynamoRateLimiter implements RateLimiter {
  constructor(private readonly db: DynamoDBDocumentClient, private readonly table: string, private readonly now: () => Date) {}
  async allow(subject: string, windowKey: string, limit: number, ttlSeconds = 300): Promise<boolean> {
    const r = await this.db.send(new UpdateCommand({
      TableName: this.table, Key: { PK: pk(subject), SK: `RATE#${windowKey}` },
      UpdateExpression: 'ADD hits :one SET #t = :ttl', ExpressionAttributeNames: { '#t': 'ttl' },
      ExpressionAttributeValues: { ':one': 1, ':ttl': Math.floor(this.now().getTime() / 1000) + ttlSeconds },
      ReturnValues: 'UPDATED_NEW',
    }));
    return Number(r.Attributes?.hits ?? 0) <= limit;
  }
}

function toMeta(i: Item): TenantMeta {
  return {
    status: i.status as TenantMeta['status'], revision: i.revision as number, epoch: (i.epoch as number | undefined) ?? 1, recordCount: i.recordCount as number,
    minRetainedRevision: i.minRetainedRevision as number, syncState: (i.syncState as SyncState | undefined) ?? 'not_enrolled',
    consentVersion: (i.consentVersion as number | null | undefined) ?? null, consentUpdatedAt: (i.consentUpdatedAt as string | null | undefined) ?? null,
    purge: (i.purge as PurgeJob | undefined) ?? null, createdAt: i.createdAt as string, updatedAt: i.updatedAt as string,
  };
}
function toRecord(i: Item): StoredRecord {
  return { kind: i.kind as RecordKind, recordId: i.recordId as string, version: i.version as number, schemaVersion: (i.schemaVersion as number | undefined) ?? 1, deleted: i.deleted as boolean, data: (i.data ?? null) as Record<string, unknown> | null, revision: i.revision as number, createdAt: i.createdAt as string, updatedAt: i.updatedAt as string };
}
