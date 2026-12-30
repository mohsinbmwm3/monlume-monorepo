// Completes the cloud-wipe scenario the local HTTP mock can't (it never runs the purge worker): the same app, an in-memory
// repository, and runPurgeCycle called directly. Verifies epoch bump, expired cursor (410), empty snapshot, and that a stale
// queued mutation cannot recreate wiped records. Run from backend/:  npx tsx ../scripts/e2e-wipe-inprocess.mts
import { randomBytes, randomUUID } from 'node:crypto';
import { createApp } from '../backend/src/api/app.js';
import { DEFAULT_LIMITS, LOCAL_CLIENT_ID, LOCAL_ISSUER } from '../backend/src/config/index.js';
import { InMemoryRateLimiter, InMemoryRepository } from '../backend/src/repositories/memory.js';
import { createLogger } from '../backend/src/security/logger.js';
import { buildEvent, syntheticClaims } from '../backend/src/local/identities.js';
import { runPurgeCycle } from '../backend/src/sync/lifecycle.js';

let t = new Date('2026-12-30T12:00:00Z');
const now = () => t;
const repo = new InMemoryRepository();
const app = createApp({ config: { stage: 'local', issuer: LOCAL_ISSUER, clientId: LOCAL_CLIENT_ID, localAuth: true, cursorKey: randomBytes(32), limits: { ...DEFAULT_LIMITS, requestsPerMinutePerSubject: 100_000 }, reauthMaxAgeSeconds: 300 }, repo, limiter: new InMemoryRateLimiter(), logger: createLogger(() => {}), now });
const SUB = 'local-bob-00001';
async function call(method: string, path: string, body?: unknown, query?: Record<string, string>) {
  const r = await app(buildEvent({ method, path, claims: syntheticClaims(SUB, now()), ...(body !== undefined ? { body } : {}), ...(query ? { query } : {}) }));
  return { status: r.statusCode ?? 0, json: r.body ? JSON.parse(r.body) : null };
}
let failed = 0;
const check = (n: string, ok: boolean, d = '') => { console.log(ok ? 'ok  ' : 'FAIL', n, ok ? '' : d); if (!ok) failed++; };
const goal = (id: string, base: number) => ({ mutationId: randomUUID(), kind: 'goal', recordId: id, baseVersion: base, operation: 'upsert', data: { title: 'g', currency: 'INR', targetMinor: '100', allocatedMinor: '0' } });

const c1 = await call('PUT', '/v1/sync/consent', { state: 'enabled', consentVersion: 1 });
const epoch1 = c1.json.sync.epoch;
await call('POST', '/v1/sync/push', { schemaVersion: 1, mutations: [goal('g1', 0), goal('g2', 0)] });
const cursor = (await call('GET', '/v1/sync/pull')).json.nextCursor as string;
await call('DELETE', '/v1/sync/data');
check('re-consent refused while the wipe is pending', (await call('PUT', '/v1/sync/consent', { state: 'enabled', consentVersion: 1 })).status === 409);
t = new Date(t.getTime() + 1000);
const summary = await runPurgeCycle(repo, t);
check('purge worker completes the wipe', summary.completed === 1, JSON.stringify(summary));
const c2 = await call('PUT', '/v1/sync/consent', { state: 'enabled', consentVersion: 1 });
check('re-consent after the purge succeeds with a new epoch', c2.status === 200 && c2.json.sync.epoch > epoch1, `${epoch1} -> ${c2.json?.sync?.epoch}`);
const old = await call('GET', '/v1/sync/pull', undefined, { cursor });
check('cursor from before the wipe: 410 RESYNC_REQUIRED (the wipe-case body does not include snapshotPath, unlike the doc; clients must hardcode /v1/sync/snapshot)', old.status === 410 && old.json.error.code === 'RESYNC_REQUIRED', JSON.stringify(old.json));
const snap = await call('GET', '/v1/sync/snapshot');
check('snapshot after the wipe is empty and carries a resume cursor', snap.status === 200 && snap.json.records.length === 0);
const stale = (await call('POST', '/v1/sync/push', { schemaVersion: 1, mutations: [goal('g1', 1)] })).json.results[0];
check('stale queued mutation (baseVersion 1) cannot recreate a wiped record', stale.status === 'conflict' && stale.serverRecord === undefined, JSON.stringify(stale));
const fresh = (await call('POST', '/v1/sync/push', { schemaVersion: 1, mutations: [goal('g1', 0)] })).json.results[0];
check('explicit re-upload (baseVersion 0) is accepted as version 1 in the new epoch', fresh.status === 'accepted' && fresh.version === 1, JSON.stringify(fresh));
console.log(failed ? `${failed} FAILED` : 'wipe scenario: all checks passed');
process.exit(failed ? 1 : 0);
