#!/usr/bin/env node
// End-to-end sync protocol check against the LOCAL mock backend, using only fictional records and the synthetic
// identities. It plays the same steps the iOS sync engine performs (two isolated "devices" of one account, a second user,
// offline edits, conflicts, tombstones, consent withdrawal, cloud wipe, expired cursors, malformed input) so the protocol
// the Swift client depends on is verified against the real server code. Usage:
//   cd backend && npm run local &      (http://127.0.0.1:8787)
//   node scripts/e2e-local-sync.mjs [http://127.0.0.1:8787]
import { readFileSync } from 'node:fs';
import { randomUUID } from 'node:crypto';

const BASE = process.argv[2] ?? 'http://127.0.0.1:8787';
const fx = JSON.parse(readFileSync(new URL('../contracts/records/records.v1.json', import.meta.url), 'utf8')).records;
const results = [];
let failed = 0;
const canon = (v) => JSON.stringify(sort(v));
const sort = (v) => (Array.isArray(v) ? v.map(sort) : v && typeof v === 'object' ? Object.fromEntries(Object.keys(v).sort().map((k) => [k, sort(v[k])])) : v);

async function api(who, method, path, body, extraHeaders = {}) {
  const headers = { accept: 'application/json', ...(who ? { 'x-local-identity': who } : {}), ...extraHeaders };
  if (body !== undefined) headers['content-type'] = 'application/json';
  const res = await fetch(BASE + path, { method, headers, body: body === undefined ? undefined : typeof body === 'string' ? body : JSON.stringify(body) });
  const text = await res.text();
  let json = null; try { json = JSON.parse(text); } catch { /* not json */ }
  return { status: res.status, json, text };
}
function check(name, cond, detail = '') { results.push({ name, ok: !!cond, detail }); if (!cond) { failed++; console.error('FAIL', name, detail); } else console.log('ok  ', name); }

const TIERS = [['bankAccount', 'creditCard', 'sourceDocument', 'investmentHolding', 'goal', 'planAssumptions', 'netWorthSnapshot', 'loan:nocard'],
  ['balanceSnapshot', 'bankTransaction', 'cardSnapshot', 'cardTransaction:nolink', 'valuationSnapshot', 'loan:card'],
  ['cardTransaction:link', 'statement'], ['correction']];
function tierOf(r) {
  const k = r.kind === 'loan' ? (r.data.cardId ? 'loan:card' : 'loan:nocard') : r.kind === 'cardTransaction' ? (r.data.linkedEntryId ? 'cardTransaction:link' : 'cardTransaction:nolink') : r.kind;
  return TIERS.findIndex((t) => t.includes(k));
}
const upsert = (r, baseVersion = 0, mutationId = randomUUID()) => ({ mutationId, kind: r.kind, recordId: r.recordId, baseVersion, operation: 'upsert', data: r.data });
const push = (who, mutations) => api(who, 'POST', '/v1/sync/push', { schemaVersion: 1, mutations });
async function pullAll(who, cursor = '') {
  const changes = []; let page, n = 0;
  do {
    page = await api(who, 'GET', `/v1/sync/pull?limit=7${cursor ? `&cursor=${encodeURIComponent(cursor)}` : ''}`);
    if (page.status !== 200) return { status: page.status, json: page.json, changes, cursor };
    changes.push(...page.json.changes); cursor = page.json.nextCursor; n++;
  } while (page.json.hasMore && n < 50);
  return { status: 200, changes, cursor, pages: n, epoch: page.json.epoch, high: page.json.highWaterRevision };
}

(async () => {
  const health = await api(null, 'GET', '/health'); if (health.status !== 200) { console.error(`Backend not reachable at ${BASE}`); process.exit(2); }
  const WHO = 'bob', OTHER = 'alice';

  // 0. Bob starts without sync. Nothing may be uploaded before consent.
  let me = (await api(WHO, 'GET', '/v1/me')).json;
  check('bob starts not enrolled', me.sync.state === 'not_enrolled');
  const pre = await push(WHO, [upsert(fx[0])]);
  check('push before consent is refused (403 or per-mutation SYNC_NOT_ENABLED)', pre.status === 403 || pre.json?.results?.[0]?.error?.code === 'SYNC_NOT_ENABLED', pre.text.slice(0, 120));
  const wrongConsent = await api(WHO, 'PUT', '/v1/sync/consent', { state: 'enabled', consentVersion: 99 });
  check('consent with a wrong version is rejected (CONSENT_VERSION_MISMATCH)', wrongConsent.status === 400 && wrongConsent.json.error.code === 'CONSENT_VERSION_MISMATCH', wrongConsent.text.slice(0, 120));
  const consent = await api(WHO, 'PUT', '/v1/sync/consent', { state: 'enabled', consentVersion: me.sync.requiredConsentVersion });
  check('explicit versioned consent enables sync', consent.status === 200 && consent.json.sync.state === 'enabled');
  const epoch1 = consent.json.sync.epoch;

  // 1-3. Device A pushes every fixture record in dependency order, batches of at most 25.
  const ordered = [...fx].sort((a, b) => tierOf(a) - tierOf(b));
  const ver = new Map(); let accepted = 0;
  for (let i = 0; i < ordered.length; i += 25) {
    const batch = ordered.slice(i, i + 25); const res = await push(WHO, batch.map((r) => upsert(r)));
    check(`push batch ${i / 25 + 1}: HTTP 200`, res.status === 200, res.text.slice(0, 200));
    res.json.results.forEach((x, j) => { if (x.status === 'accepted') { accepted++; ver.set(`${x.kind}/${x.recordId}`, x.version); } else console.error('  not accepted', batch[j].kind, batch[j].recordId, JSON.stringify(x)); });
  }
  check(`all ${fx.length} fixture records accepted by the real engine (one of each of 14 kinds)`, accepted === fx.length, `${accepted}/${fx.length}`);

  // 4-5. Device B (fresh, no cursor) pulls everything, paginated, and must see byte-identical canonical data.
  const b = await pullAll(WHO);
  check('device B pull is paginated (several pages of 7)', b.pages >= 3, `pages=${b.pages}`);
  const byKey = new Map(b.changes.map((c) => [`${c.kind}/${c.recordId}`, c]));
  check('device B received every record', byKey.size === fx.length, `${byKey.size}`);
  const identical = fx.every((r) => { const c = byKey.get(`${r.kind}/${r.recordId}`); return c && canon(c.data) === canon(r.data) && c.operation === 'upsert' && c.version === 1; });
  check('records returned to device B are canonically identical to what device A sent (every field, every kind)', identical);
  const revs = b.changes.map((c) => c.revision); check('revisions are contiguous and ordered', revs.every((r, i) => i === 0 || r === revs[i - 1] + 1));

  // 6. Identical financial calculations: contract rules over the pulled statement == server cost of credit.
  const stmt = byKey.get('statement/stmt-aurora-202612').data;
  const sum = (cat) => stmt.lines.filter((l) => l.category === cat).reduce((s, l) => s + BigInt(l.amountMinor), 0n);
  const clientNet = sum('financeInterest') + sum('annualFee') + sum('lateFee') + sum('gst') - sum('reversal');
  const coc = await api(WHO, 'GET', '/v1/cost-of-credit');
  check('server cost-of-credit net equals the client-side contract calculation on device B\'s copy', coc.status === 200 && BigInt(coc.json.charges.netMinor) === clientNet, `server ${coc.json?.charges?.netMinor} client ${clientNet}`);
  const recon = await api(WHO, 'GET', '/v1/reconciliation');
  const r0 = recon.json?.results?.[0];
  const computed = BigInt(stmt.openingMinor) + stmt.lines.reduce((s, l) => s + (l.direction === 'debit' ? 1n : -1n) * BigInt(l.amountMinor), 0n);
  check('server reconciliation computed closing equals opening + debits - credits', r0 && BigInt(r0.computedClosingMinor) === computed, `${r0?.computedClosingMinor} vs ${computed} status=${r0?.status}`);

  // 7. Offline edit on A, conflicting edit on B, user-directed resolution.
  const goal = fx.find((r) => r.kind === 'goal');
  const editA = { ...goal, data: { ...goal.data, allocatedMinor: '16000000' } };
  const editB = { ...goal, data: { ...goal.data, allocatedMinor: '17000000', title: 'Emergency fund (B)' } };
  const a1 = (await push(WHO, [upsert(editA, 1)])).json.results[0];
  check('device A offline edit is accepted after reconnecting (v2)', a1.status === 'accepted' && a1.version === 2);
  const bMut = upsert(editB, 1); const b1 = (await push(WHO, [bMut])).json.results[0];
  check('device B stale edit is reported as a conflict with the server record', b1.status === 'conflict' && b1.error.code === 'VERSION_CONFLICT' && b1.serverRecord.version === 2 && b1.serverRecord.data.allocatedMinor === '16000000');
  const keepMine = (await push(WHO, [upsert(editB, b1.serverRecord.version)])).json.results[0];
  check('resolution "keep mine": resend with baseVersion = server version and a new mutationId is accepted (v3)', keepMine.status === 'accepted' && keepMine.version === 3);

  // 8. Idempotent retries.
  const m = upsert({ ...goal, data: { ...goal.data, allocatedMinor: '18000000' } }, 3);
  const first = (await push(WHO, [m])).json.results[0], again = (await push(WHO, [m])).json.results[0];
  check('retry of an accepted mutation returns duplicate with the original version', first.status === 'accepted' && again.status === 'duplicate' && again.version === first.version);
  const reuse = (await push(WHO, [{ ...m, data: { ...m.data, allocatedMinor: '19000000' } }])).json.results[0];
  check('same mutationId with a different body is rejected (IDEMPOTENCY_KEY_REUSED)', reuse.status === 'invalid' && reuse.error.code === 'IDEMPOTENCY_KEY_REUSED');
  const mixed = (await push(WHO, [m, upsert(fx.find((r) => r.kind === 'goal' && false) ?? { kind: 'goal', recordId: 'goal-new', data: { title: 'Trip', currency: 'INR', targetMinor: '5000000', allocatedMinor: '0' } })])).json.results;
  check('a replayed batch re-delivers duplicates and applies only the new mutation', mixed[0].status === 'duplicate' && mixed[1].status === 'accepted');

  // 9. Tombstones: delete, pull sees it, stale writes and re-creation are refused.
  const del = (await push(WHO, [{ mutationId: randomUUID(), kind: 'goal', recordId: 'goal-new', baseVersion: 1, operation: 'delete' }])).json.results[0];
  check('delete is accepted (tombstone)', del.status === 'accepted' && del.version === 2);
  const afterB = await pullAll(WHO, b.cursor);
  const tomb = afterB.changes.find((c) => c.recordId === 'goal-new' && c.operation === 'delete');
  check('device B receives the tombstone (operation delete, data null)', !!tomb && tomb.data === null);
  const recreate = (await push(WHO, [upsert({ kind: 'goal', recordId: 'goal-new', data: { title: 'Trip', currency: 'INR', targetMinor: '5000000', allocatedMinor: '0' } }, 2)])).json.results[0];
  check('a stale/queued upsert cannot resurrect a deleted record (conflict RECORD_DELETED)', recreate.status === 'conflict' && recreate.error.code === 'RECORD_DELETED');
  const recreate0 = (await push(WHO, [upsert({ kind: 'goal', recordId: 'goal-new', data: { title: 'Trip', currency: 'INR', targetMinor: '5000000', allocatedMinor: '0' } }, 0)])).json.results[0];
  check('even baseVersion 0 cannot reuse a deleted id (client must mint a new id)', recreate0.status === 'conflict');
  const immut = (await push(WHO, [upsert(fx.find((r) => r.kind === 'statement'), 1)])).json.results[0];
  check('statements are insert-only (IMMUTABLE_RECORD)', immut.status === 'invalid' && immut.error.code === 'IMMUTABLE_RECORD');
  const dangling = (await push(WHO, [upsert({ kind: 'cardTransaction', recordId: 'ent-x', data: { ...fx.find((r) => r.recordId === 'ent-buy-1').data, cardId: 'no-such-card' } })])).json.results[0];
  check('references to a missing record are rejected (REFERENCE_NOT_FOUND)', dangling.status === 'invalid' && dangling.error.code === 'REFERENCE_NOT_FOUND');

  // 10. Validation and limits.
  const bad = (await push(WHO, [upsert({ kind: 'goal', recordId: 'goal-bad', data: { title: 'x', targetMinor: 5000000 } })])).json.results[0];
  check('money sent as a JSON number is rejected with path-only issues', bad.status === 'invalid' && bad.error.issues.some((i) => i.path === 'targetMinor'));
  const v2 = await api(WHO, 'POST', '/v1/sync/push', { schemaVersion: 2, mutations: [] });
  check('unsupported schema version is rejected (400)', v2.status === 400, v2.text.slice(0, 100));
  const many = await push(WHO, Array.from({ length: 26 }, (_, i) => upsert({ kind: 'goal', recordId: `g-${i}`, data: { title: 't', targetMinor: '100' } })));
  check('more than 25 mutations per batch is rejected', many.status === 400 || many.status === 413, String(many.status));
  const huge = await api(WHO, 'POST', '/v1/sync/push', JSON.stringify({ schemaVersion: 1, mutations: [], pad: 'x'.repeat(140 * 1024) }));
  check('body over 128 KiB is rejected (413)', huge.status === 413, String(huge.status));
  const nonJson = await api(WHO, 'POST', '/v1/sync/push', 'not json', { 'content-type': 'text/plain' });
  check('wrong content type / non-JSON body is rejected (400 or 415; the local mock answers 400)', nonJson.status === 400 || nonJson.status === 415, String(nonJson.status));

  // 11. Concurrency: parallel pushes keep revisions contiguous; racing creates of one id yield exactly one winner.
  const before = (await pullAll(WHO, b.cursor)).high;
  const par = await Promise.all(Array.from({ length: 8 }, (_, i) => push(WHO, [upsert({ kind: 'goal', recordId: `par-${i}`, data: { title: `p${i}`, targetMinor: '100' } })])));
  check('8 parallel single-mutation pushes are all accepted', par.every((p) => p.json.results[0].status === 'accepted'), par.map((p) => p.json.results[0].status + ':' + (p.json.results[0].error?.code ?? '')).join(','));
  const race = await Promise.all(Array.from({ length: 5 }, () => push(WHO, [upsert({ kind: 'goal', recordId: 'race-1', data: { title: 'r', targetMinor: '100' } })])));
  const winners = race.filter((r) => r.json.results[0].status === 'accepted').length;
  check('5 racing creates of the same id: exactly one accepted, others conflict', winners === 1, `winners=${winners}`);
  const afterPar = await pullAll(WHO, b.cursor);
  const rr = afterPar.changes.map((c) => c.revision); check('revisions stay gap-free after concurrent writes', rr.every((r, i) => i === 0 || r === rr[i - 1] + 1));

  // 12. Snapshot-based resync (paged) matches the pull.
  let snapCursor = '', snapRecords = [], snap, pages = 0;
  do { snap = await api(WHO, 'GET', `/v1/sync/snapshot?limit=10${snapCursor ? `&cursor=${encodeURIComponent(snapCursor)}` : ''}`); snapRecords.push(...snap.json.records); snapCursor = snap.json.nextCursor; pages++; } while (snap.json.hasMore && pages < 30);
  const live = new Map(); for (const c of (await pullAll(WHO)).changes) { if (c.operation === 'delete') live.delete(`${c.kind}/${c.recordId}`); else live.set(`${c.kind}/${c.recordId}`, c); }
  check('snapshot returns exactly the live (non-deleted) records and a resumeCursor', snapRecords.length === live.size && !!snap.json.resumeCursor && snapRecords.every((r) => canon(live.get(`${r.kind}/${r.recordId}`)?.data) === canon(r.data)), `${snapRecords.length} vs ${live.size}`);
  const resume = await pullAll(WHO, snap.json.resumeCursor);
  check('pulling from resumeCursor after the snapshot yields nothing new when idle', resume.status === 200 && resume.changes.length === 0);

  // 13. Account isolation.
  const aliceSnap = await api(OTHER, 'GET', '/v1/sync/snapshot?limit=100');
  check('another user (alice) never sees bob\'s records', aliceSnap.status === 200 && !aliceSnap.json.records.some((r) => ['goal-new', 'par-0', 'race-1'].includes(r.recordId)));
  const aliceProbe = (await push(OTHER, [upsert({ kind: 'goal', recordId: 'par-0', data: { title: 'x', targetMinor: '100' } }, 1)])).json.results[0];
  check('alice cannot update bob\'s record by id (conflict, nothing about bob\'s data revealed)', aliceProbe.status === 'conflict' && aliceProbe.serverRecord === undefined);
  const bobCursorOnAlice = await api(OTHER, 'GET', `/v1/sync/pull?cursor=${encodeURIComponent(b.cursor)}`);
  check('a cursor issued to bob is useless to alice (rejected)', bobCursorOnAlice.status >= 400, String(bobCursorOnAlice.status));
  const tampered = await api(WHO, 'GET', `/v1/sync/pull?cursor=${encodeURIComponent(b.cursor.slice(0, -3) + 'AAA')}`);
  check('a tampered cursor is rejected (400 INVALID_CURSOR)', tampered.status === 400 && tampered.json.error.code === 'INVALID_CURSOR', tampered.text.slice(0, 100));

  // 14. Consent withdrawal, then cloud wipe, then expired cursor and stale mutations.
  const staleCursor = (await pullAll(WHO)).cursor;
  const off = await api(WHO, 'PUT', '/v1/sync/consent', { state: 'disabled', consentVersion: 1 });
  check('consent withdrawal disables sync', off.status === 200 && off.json.sync.state === 'disabled');
  const pullOff = await api(WHO, 'GET', '/v1/sync/pull'); check('pull after withdrawal is refused (403 SYNC_NOT_ENABLED)', pullOff.status === 403 && pullOff.json.error.code === 'SYNC_NOT_ENABLED');
  const pushOff = await push(WHO, [upsert({ kind: 'goal', recordId: 'late', data: { title: 'x', targetMinor: '100' } })]);
  check('push after withdrawal is refused', pushOff.status === 403 || pushOff.json?.results?.[0]?.status === 'invalid');
  const on2 = await api(WHO, 'PUT', '/v1/sync/consent', { state: 'enabled', consentVersion: 1 });
  const kept = await pullAll(WHO); check('withdrawal alone keeps cloud data; re-consenting restores access without re-upload', on2.status === 200 && kept.changes.length > 0);
  const wipe = await api(WHO, 'DELETE', '/v1/sync/data');
  check('cloud wipe is accepted (202) and disables sync', wipe.status === 202 && wipe.json.syncDisabled === true, wipe.text.slice(0, 120));
  const afterWipe = await api(WHO, 'GET', '/v1/me');
  check('wipe leaves the account, sync disabled, wipePending true until the purge worker runs', afterWipe.json.sync.state === 'disabled' && afterWipe.json.sync.wipePending === true);
  const re = await api(WHO, 'PUT', '/v1/sync/consent', { state: 'enabled', consentVersion: 1 });
  check('re-consent while the wipe is pending is refused (409 WIPE_IN_PROGRESS)', re.status === 409 && re.json.error.code === 'WIPE_IN_PROGRESS');
  const expired = await api(WHO, 'GET', `/v1/sync/pull?cursor=${encodeURIComponent(staleCursor)}`);
  check('pull while sync is off is refused even with an old cursor (403)', expired.status === 403);
  console.log('note: the local mock never runs the purge worker, so epoch change / 410 after a wipe is covered by scripts/e2e-wipe-inprocess.mts instead.');

  // 15. Derived views are refused while sync is off.
  const ovOff = await api(WHO, 'GET', '/v1/overview'); check('derived views are refused while sync is off (403)', ovOff.status === 403);

  console.log(`\n${results.length - failed}/${results.length} checks passed`);
  process.exit(failed ? 1 : 0);
})().catch((e) => { console.error(e); process.exit(2); });
