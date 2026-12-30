import { describe, expect, it } from 'vitest';
import { IDS, seedMutations } from '../../src/local/seed.js';
import { ALICE, BOB, acct, del, harness, push, upsert, uuid } from '../helpers.js';

const seeded = async () => {
  const h = harness();
  const r = await push(h, seedMutations());
  expect(r.body.results.map((x: { status: string }) => x.status)).toEqual(Array(seedMutations().length).fill('accepted'));
  return h;
};

describe('GET /v1/overview', () => {
  it('computes deterministic, sourced totals from the fictional seed', async () => {
    const h = await seeded();
    const r = await h.call({ path: '/v1/overview' });
    expect(r.status).toBe(200);
    const o = r.body;
    expect(o.cash.totalMinor).toBe('28500000');
    expect(o.cash.sources).toEqual([IDS.snapshot]);
    // card exposure = 4,250,000 + 1,200,000 + 6,000,000 (pending 150,000 excluded)
    expect(o.cards.items[0].exposureMinor ?? o.cards.items.find((c: any) => c.cardId === IDS.card).exposureMinor).toBe('11450000');
    const card = o.cards.items.find((c: any) => c.cardId === IDS.card);
    expect(card.pendingMinor).toBe('150000');
    expect(card.estimatedUtilizationBps).toBe('3817');
    // second card has no statement → incomplete, flagged, never zero
    const add = o.cards.items.find((c: any) => c.cardId === IDS.card2);
    expect(add.exposureMinor).toBeNull();
    expect(o.coverage.complete).toBe(false);
    expect(o.coverage.warnings.map((w: any) => w.code)).toContain('CARD_EXPOSURE_INCOMPLETE');
    // shared limit group: incomplete because add-on card has no statement, limit counted once
    expect(o.cards.limitGroups[0]).toMatchObject({ groupId: IDS.limitGroup, creditLimitMinor: '30000000', complete: false });
    // non-card loan counted; investments valued; net worth of known items
    expect(o.loans.nonCardOutstandingMinor).toBe('45000000');
    expect(o.investments.totalValueMinor).toBe('17250000');
    expect(o.investments.items[0].absoluteReturnBps).toBe('1500');
    expect(o.investments.items[0].xirrBps).not.toBeNull();
    expect(o.netWorth).toMatchObject({ assetsMinor: '45750000', liabilitiesMinor: '56450000', netWorthMinor: '-10700000', isTrueTotal: false });
  });
  it('does not count a card-linked EMI twice; warns when card lacks future EMI principal', async () => {
    const h = harness();
    const cardId = uuid();
    await push(h, [
      upsert('creditCard', cardId, { issuer: 'D', nickname: 'N', currency: 'INR' }),
      upsert('cardStatement', uuid(), { cardId, currency: 'INR', statementDate: '2026-12-15', dueDate: '2027-01-04', creditLimitMinor: '100000', remainingBilledMinor: '1000', postedUnbilledMinor: '0', futureEmiPrincipalMinor: '5000', asOf: '2026-12-30T00:00:00Z', source: 'manual' }),
      upsert('loan', uuid(), { name: 'Phone EMI', lenderName: 'D', cardId, currency: 'INR', outstandingPrincipalMinor: '5000', status: 'active', asOf: '2026-12-30T00:00:00Z', source: 'manual' }),
    ]);
    const o = (await h.call({ path: '/v1/overview' })).body;
    expect(o.netWorth.liabilitiesMinor).toBe('6000'); // 1000 + 0 + 5000, EMI once
    expect(o.loans.nonCardOutstandingMinor).toBe('0');
    expect(o.loans.cardLinkedCount).toBe(1);
    expect(o.coverage.complete).toBe(true);
  });
  it('treats missing statement components as unknown, not zero', async () => {
    const h = harness();
    const cardId = uuid();
    await push(h, [
      upsert('creditCard', cardId, { issuer: 'D', nickname: 'N', currency: 'INR' }),
      upsert('cardStatement', uuid(), { cardId, currency: 'INR', statementDate: '2026-12-15', dueDate: '2027-01-04', creditLimitMinor: '100000', remainingBilledMinor: '1000', asOf: '2026-12-30T00:00:00Z', source: 'manual' }),
    ]);
    const o = (await h.call({ path: '/v1/overview' })).body;
    expect(o.cards.items[0]).toMatchObject({ exposureMinor: null, knownPartMinor: '1000', complete: false, missingComponents: ['postedUnbilled', 'futureEmiPrincipal'] });
    expect(o.netWorth.isTrueTotal).toBe(false);
  });
  it('ignores deleted records and orphans (broken links) with warnings; empty tenant is valid', async () => {
    const h = harness();
    expect((await h.call({ path: '/v1/overview' })).body.netWorth.netWorthMinor).toBe('0');
    const accountId = uuid();
    const snapId = uuid();
    await push(h, [
      upsert('bankAccount', accountId, acct()),
      upsert('balanceSnapshot', snapId, { accountId, balanceMinor: '1000', currency: 'INR', balanceType: 'ledger', asOf: '2026-12-30T00:00:00Z', source: 'manual' }),
    ]);
    await push(h, [del('bankAccount', accountId, 1)]);
    const o = (await h.call({ path: '/v1/overview' })).body;
    expect(o.cash.totalMinor).toBe('0');
    expect(o.coverage.warnings.map((w: any) => w.code)).toContain('ORPHAN_BALANCE_SNAPSHOT');
  });
  it('uses the newest snapshot by asOf (not by arrival order) and prefers ledger over available', async () => {
    const h = harness();
    const accountId = uuid();
    const snap = (amt: string, asOf: string, type = 'ledger') => upsert('balanceSnapshot', uuid(), { accountId, balanceMinor: amt, currency: 'INR', balanceType: type, asOf, source: 'manual' });
    await push(h, [upsert('bankAccount', accountId, acct()), snap('300', '2026-12-30T00:00:00Z'), snap('100', '2026-12-01T00:00:00Z'), snap('999', '2026-12-31T00:00:00Z', 'available')]);
    const o = (await h.call({ path: '/v1/overview' })).body;
    expect(o.cash.totalMinor).toBe('300');
  });
  it('does not mix currencies into INR totals', async () => {
    const h = harness();
    const accountId = uuid();
    await push(h, [
      upsert('bankAccount', accountId, acct({ currency: 'USD' })),
      upsert('balanceSnapshot', uuid(), { accountId, balanceMinor: '500000', currency: 'USD', balanceType: 'ledger', asOf: '2026-12-30T00:00:00Z', source: 'manual' }),
    ]);
    const o = (await h.call({ path: '/v1/overview' })).body;
    expect(o.cash.totalMinor).toBe('0');
    expect(o.coverage.warnings.map((w: any) => w.code)).toContain('CURRENCY_EXCLUDED');
  });
  it('is tenant-scoped and requires the read scope', async () => {
    const h = await seeded();
    const bob = (await h.call({ path: '/v1/overview', sub: BOB })).body;
    expect(bob.cash.totalMinor).toBe('0');
    expect(bob.cards.items).toEqual([]);
    expect(JSON.stringify(bob)).not.toContain(IDS.card);
    expect((await h.call({ path: '/v1/overview', sub: ALICE, claims: { scope: 'monlume/write' } })).status).toBe(403);
  });
});

describe('GET /v1/audit/charges', () => {
  const q = (o: Record<string, string> = {}) => ({ from: '2026-12-01', to: '2026-12-31', ...o });
  it('breaks down charges with references; reversal verified and linked; billed ≠ paid', async () => {
    const h = await seeded();
    const r = await h.call({ path: '/v1/audit/charges', query: q({ cardId: IDS.card }) });
    expect(r.status).toBe(200);
    expect(r.body).toMatchObject({
      interestMinor: '82500', feesMinor: '59000', taxesMinor: '25500', grossChargesMinor: '167000',
      verifiedReversalsMinor: '59000', netChargesMinor: '108000', confirmedPaidMinor: '82500', billedNotConfirmedPaidMinor: '84500',
    });
    expect(r.body.references.reversals).toEqual([IDS.reversal]);
    expect(r.body.warnings).toEqual([]);
  });
  it('filters by period and card; empty result is zeros with no references', async () => {
    const h = await seeded();
    const none = await h.call({ path: '/v1/audit/charges', query: q({ cardId: IDS.card2 }) });
    expect(none.body.grossChargesMinor).toBe('0');
    const out = await h.call({ path: '/v1/audit/charges', query: { from: '2025-01-01', to: '2025-01-31' } });
    expect(out.body.references.charges).toEqual([]);
  });
  it('validates query: missing/invalid dates, reversed range, huge range, unknown params, bad card id', async () => {
    const h = await seeded();
    const bad = [{}, { from: '2026-12-01' }, q({ from: 'x' }), q({ from: '2026-12-31', to: '2026-12-01' }), { from: '1900-01-01', to: '2026-01-01' }, q({ extra: '1' }), q({ cardId: 'nope' }), q({ currency: 'XXX' })];
    for (const query of bad) expect((await h.call({ path: '/v1/audit/charges', query })).status, JSON.stringify(query)).toBe(400);
  });
  it('flags a reversal whose linked fee was deleted/never existed instead of subtracting it', async () => {
    const h = harness();
    const cardId = uuid();
    await push(h, [
      upsert('creditCard', cardId, { issuer: 'D', nickname: 'N', currency: 'INR' }),
      upsert('cardTransaction', uuid(), { cardId, kind: 'fee', amountMinor: '500', currency: 'INR', date: '2026-12-10', status: 'billed', source: 'manual' }),
    ]);
    const missing = uuid();
    const rev = upsert('cardTransaction', uuid(), { cardId, kind: 'feeReversal', amountMinor: '500', currency: 'INR', date: '2026-12-11', status: 'posted', verified: true, linkedRecordId: missing, source: 'manual' });
    expect((await push(h, [rev])).body.results[0].error.code).toBe('REFERENCE_NOT_FOUND'); // link validated on write
  });
});

describe('plan, export, deletion lifecycle', () => {
  it('plan/preview and export return 501 (not mock success) after auth+scope checks', async () => {
    const h = harness();
    for (const [method, path] of [['POST', '/v1/plan/preview'], ['POST', '/v1/account/export']] as const) {
      const r = await h.call({ method, path, body: {} });
      expect(r.status).toBe(501);
      expect(r.body.error.code).toBe('NOT_IMPLEMENTED');
      expect((await h.call({ method, path, sub: null })).status).toBe(401);
    }
  });
  it('DELETE /v1/account requires recent re-authentication', async () => {
    const h = harness();
    const old = Math.floor(h.clock.now.getTime() / 1000) - 3600;
    const r = await h.call({ method: 'DELETE', path: '/v1/account', claims: { auth_time: old } });
    expect(r.status).toBe(403);
    expect(r.body.error.code).toBe('REAUTH_REQUIRED');
    expect((await h.call({ method: 'DELETE', path: '/v1/account', claims: { auth_time: undefined } })).status).toBe(403);
    expect((await h.call({ path: '/v1/me' })).body.user.status).toBe('active');
  });
  it('deletion freezes access immediately even though the token is still valid; delete is idempotent', async () => {
    const h = await seeded();
    const d = await h.call({ method: 'DELETE', path: '/v1/account' });
    expect(d.status).toBe(202);
    expect(d.body).toMatchObject({ status: 'deletion_pending', accessFrozen: true });
    for (const [method, path, body] of [['GET', '/v1/me'], ['GET', '/v1/overview'], ['GET', '/v1/sync/pull'], ['POST', '/v1/sync/push', { schemaVersion: 1, mutations: [upsert('goal', uuid(), { name: 'g', currency: 'INR', targetMinor: '1' })] }]] as const) {
      const r = await h.call({ method, path, body });
      expect(r.status, path).toBe(403);
      expect(r.body.error.code).toBe('ACCOUNT_FROZEN');
    }
    expect((await h.call({ method: 'DELETE', path: '/v1/account' })).status).toBe(202);
    expect((await h.call({ path: '/v1/me', sub: BOB })).status).toBe(200); // other tenants unaffected
  });
  it('after purge the account is never recreated by a stale token and no financial data remains', async () => {
    const { purgeAccount } = await import('../../src/sync/lifecycle.js');
    const h = await seeded();
    await h.call({ method: 'DELETE', path: '/v1/account' });
    await purgeAccount(h.repo, ALICE, h.clock.now);
    for (const path of ['/v1/me', '/v1/overview', '/v1/sync/pull']) {
      const r = await h.call({ path });
      expect(r.status, path).toBe(403);
      expect(r.body.error.code).toBe('ACCOUNT_DELETED');
    }
    expect(await h.repo.listRecords(ALICE)).toEqual([]);
    expect(await h.repo.queryChanges(ALICE, 0, 100)).toEqual([]);
    const m = await h.repo.getMeta(ALICE);
    expect(m).toMatchObject({ status: 'deleted', recordCount: 0 });
    // replay of an old mutation id cannot resurrect anything
    expect(await h.repo.getIdempotency(ALICE, seedMutations()[0]!.mutationId)).toBeNull();
  });
});
