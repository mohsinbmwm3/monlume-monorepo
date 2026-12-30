import { describe, expect, it } from 'vitest';
import { IDS, seedMutations } from '../../src/local/seed.js';
import { ALICE, BOB, acct, card, del, harness, push, upsert, uuid } from '../helpers.js';

const seeded = async () => {
  const h = harness();
  const r = await push(h, seedMutations());
  expect(r.body.results.map((x: { status: string; error?: unknown }) => x.status), JSON.stringify(r.body.results.filter((x: { status: string }) => x.status !== 'accepted'))).toEqual(Array(seedMutations().length).fill('accepted'));
  return h;
};

const snapshot = (cardId: string, over: Record<string, unknown> = {}) => ({ cardId, currency: 'INR', asOf: '2026-12-30T00:00:00Z', provenance: 'manual', ...over });
const entry = (cardId: string, over: Record<string, unknown> = {}) => ({ cardId, title: 'Fee', kind: 'fee', amountMinor: '500', currency: 'INR', date: '2026-12-10', status: 'billed', provenance: 'manual', ...over });

describe('GET /v1/overview', () => {
  it('computes deterministic, sourced totals from the fictional seed (expected values derived by hand)', async () => {
    const h = await seeded();
    const o = (await h.call({ path: '/v1/overview' })).body;
    expect(o.cash.totalMinor).toBe('28500000');
    expect(o.cash.sources).toEqual([IDS.snapshot]);
    const c = o.cards.items.find((x: any) => x.cardId === IDS.card);
    expect(c.exposureMinor).toBe('11450000'); // 4,250,000 + 1,200,000 + 6,000,000 ; pending 150,000 excluded
    expect(c.pendingMinor).toBe('150000');
    expect(c.estimatedUtilizationBps).toBe('3817'); // 11,450,000 / 30,000,000 = 38.17%
    const add = o.cards.items.find((x: any) => x.cardId === IDS.card2);
    expect(add.exposureMinor).toBeNull(); // no snapshot: unknown, never zero
    expect(o.coverage.complete).toBe(false);
    expect(o.cards.limitGroups[0]).toMatchObject({ groupId: IDS.limitGroup, creditLimitMinor: '30000000', complete: false, mixedCurrency: false });
    expect(o.loans.nonCardOutstandingMinor).toBe('45000000');
    expect(o.loans.cardLinkedCount).toBe(1);
    expect(o.investments.totalValueMinor).toBe('17250000');
    expect(o.investments.items[0].absoluteReturnBps).toBe('1500'); // (17,250,000 - 15,000,000) / 15,000,000
    expect(o.investments.items[0].xirrBps).not.toBeNull();
    // card-linked EMI (6,000,000) equals snapshot future EMI principal => no mismatch, counted once
    expect(o.coverage.warnings.map((w: any) => w.code)).not.toContain('EMI_PRINCIPAL_MISMATCH');
    expect(o.netWorth).toMatchObject({ assetsMinor: '45750000', liabilitiesMinor: '56450000', netWorthMinor: '-10700000', isTrueTotal: false });
  });
  it('does not count a card-linked EMI twice; warns when plans and snapshot disagree', async () => {
    const h = harness();
    const cardId = uuid();
    await push(h, [
      upsert('creditCard', cardId, card()),
      upsert('cardSnapshot', uuid(), snapshot(cardId, { remainingBilledMinor: '1000', postedUnbilledMinor: '0', futureEmiPrincipalMinor: '5000' })),
      upsert('loan', uuid(), { name: 'Phone EMI', cardId, currency: 'INR', remainingPrincipalMinor: '5000', status: 'active', provenance: 'manual' }),
    ]);
    let o = (await h.call({ path: '/v1/overview' })).body;
    expect(o.netWorth.liabilitiesMinor).toBe('6000'); // 1,000 + 0 + 5,000, EMI once
    expect(o.loans.nonCardOutstandingMinor).toBe('0');
    expect(o.coverage.complete).toBe(true);
    // a second plan for the same purchase (duplicate) is detected, not silently added
    await push(h, [upsert('loan', uuid(), { name: 'Phone EMI (dup)', cardId, currency: 'INR', remainingPrincipalMinor: '5000', status: 'active', provenance: 'manual' })]);
    o = (await h.call({ path: '/v1/overview' })).body;
    expect(o.netWorth.liabilitiesMinor).toBe('6000');
    expect(o.coverage.warnings.map((w: any) => w.code)).toContain('EMI_PRINCIPAL_MISMATCH');
  });
  it('closed and foreclosed loans are not liabilities', async () => {
    const h = harness();
    await push(h, [
      upsert('loan', uuid(), { name: 'Old', currency: 'INR', remainingPrincipalMinor: '9999', status: 'closed', provenance: 'manual' }),
      upsert('loan', uuid(), { name: 'Gone', currency: 'INR', remainingPrincipalMinor: '8888', status: 'foreclosed', provenance: 'manual' }),
    ]);
    expect((await h.call({ path: '/v1/overview' })).body.loans.nonCardOutstandingMinor).toBe('0');
  });
  it('treats missing snapshot components as unknown, not zero', async () => {
    const h = harness();
    const cardId = uuid();
    await push(h, [upsert('creditCard', cardId, card()), upsert('cardSnapshot', uuid(), snapshot(cardId, { creditLimitMinor: '100000', remainingBilledMinor: '1000' }))]);
    const o = (await h.call({ path: '/v1/overview' })).body;
    expect(o.cards.items[0]).toMatchObject({ exposureMinor: null, knownPartMinor: '1000', complete: false, missingComponents: ['postedUnbilled', 'futureEmiPrincipal'], issuerReconciliation: 'unavailable' });
    expect(o.netWorth.isTrueTotal).toBe(false);
  });
  it('reports (never repairs) a difference between the issuer-stated outstanding and the estimate', async () => {
    const h = harness();
    const cardId = uuid();
    await push(h, [upsert('creditCard', cardId, card()), upsert('cardSnapshot', uuid(), snapshot(cardId, { creditLimitMinor: '100000', remainingBilledMinor: '1000', postedUnbilledMinor: '200', futureEmiPrincipalMinor: '0', issuerStatedOutstandingMinor: '1300' }))]);
    const o = (await h.call({ path: '/v1/overview' })).body;
    expect(o.cards.items[0]).toMatchObject({ exposureMinor: '1200', issuerMinusEstimateMinor: '100', issuerReconciliation: 'differs', issuerUtilizationBps: '130', estimatedUtilizationBps: '120' });
    expect(o.cards.items[0].exposureMinor).toBe('1200'); // estimate unchanged by the issuer figure
    expect(o.coverage.warnings.map((w: any) => w.code)).toContain('ISSUER_ESTIMATE_DIFFERS');
  });
  it('ignores deleted records and orphans (broken links) with warnings; empty tenant is valid', async () => {
    const h = harness();
    expect((await h.call({ path: '/v1/overview' })).body.netWorth.netWorthMinor).toBe('0');
    const accountId = uuid();
    await push(h, [
      upsert('bankAccount', accountId, acct()),
      upsert('balanceSnapshot', uuid(), { accountId, balanceMinor: '1000', currency: 'INR', balanceType: 'ledger', asOf: '2026-12-30T00:00:00Z', provenance: 'manual' }),
    ]);
    await push(h, [del('bankAccount', accountId, 1)]);
    const o = (await h.call({ path: '/v1/overview' })).body;
    expect(o.cash.totalMinor).toBe('0');
    expect(o.coverage.warnings.map((w: any) => w.code)).toContain('ORPHAN_BALANCE_SNAPSHOT');
  });
  it('uses the newest balance by asOf (not arrival order) and prefers ledger over available', async () => {
    const h = harness();
    const accountId = uuid();
    const snap = (amt: string, asOf: string, type = 'ledger') => upsert('balanceSnapshot', uuid(), { accountId, balanceMinor: amt, currency: 'INR', balanceType: type, asOf, provenance: 'manual' });
    await push(h, [upsert('bankAccount', accountId, acct()), snap('300', '2026-12-30T00:00:00Z'), snap('100', '2026-12-01T00:00:00Z'), snap('999', '2026-12-31T00:00:00Z', 'available')]);
    expect((await h.call({ path: '/v1/overview' })).body.cash.totalMinor).toBe('300');
  });
  it('does not mix currencies into INR totals; a limit group with mixed currencies is not totalled', async () => {
    const h = harness();
    const accountId = uuid();
    const group = 'grp-mixed';
    const c1 = uuid();
    const c2 = uuid();
    await push(h, [
      upsert('bankAccount', accountId, acct({ currency: 'USD' })),
      upsert('balanceSnapshot', uuid(), { accountId, balanceMinor: '500000', currency: 'USD', balanceType: 'ledger', asOf: '2026-12-30T00:00:00Z', provenance: 'manual' }),
      upsert('creditCard', c1, card({ limitGroupId: group })),
      upsert('creditCard', c2, card({ currency: 'USD', limitGroupId: group })),
      upsert('cardSnapshot', uuid(), snapshot(c1, { creditLimitMinor: '1000', remainingBilledMinor: '1', postedUnbilledMinor: '1', futureEmiPrincipalMinor: '1' })),
      upsert('cardSnapshot', uuid(), snapshot(c2, { currency: 'USD', creditLimitMinor: '1000', remainingBilledMinor: '1', postedUnbilledMinor: '1', futureEmiPrincipalMinor: '1' })),
    ]);
    const o = (await h.call({ path: '/v1/overview' })).body;
    expect(o.cash.totalMinor).toBe('0');
    expect(o.cards.knownExposureMinor).toBe('3'); // only the INR card
    expect(o.cards.limitGroups[0]).toMatchObject({ mixedCurrency: true, exposureMinor: null, estimatedUtilizationBps: null });
    const codes = o.coverage.warnings.map((w: any) => w.code);
    expect(codes).toEqual(expect.arrayContaining(['CURRENCY_EXCLUDED', 'LIMIT_GROUP_MIXED_CURRENCY', 'CARD_NON_REPORT_CURRENCY']));
  });
  it('is tenant-scoped and requires the read scope', async () => {
    const h = await seeded();
    await h.enroll(BOB);
    const bob = (await h.call({ path: '/v1/overview', sub: BOB })).body;
    expect(bob.cash.totalMinor).toBe('0');
    expect(bob.cards.items).toEqual([]);
    expect(JSON.stringify(bob)).not.toContain(IDS.card);
    expect((await h.call({ path: '/v1/overview', sub: ALICE, claims: { scope: 'monlume/write' } })).status).toBe(403);
  });
});

describe('GET /v1/audit/charges (ledger entries)', () => {
  const q = (o: Record<string, string> = {}) => ({ from: '2026-12-01', to: '2026-12-31', ...o });
  it('breaks down charges with references; verified reversal linked; billed is not paid', async () => {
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
    expect((await h.call({ path: '/v1/audit/charges', query: q({ cardId: IDS.card2 }) })).body.grossChargesMinor).toBe('0');
    expect((await h.call({ path: '/v1/audit/charges', query: { from: '2025-01-01', to: '2025-01-31' } })).body.references.charges).toEqual([]);
  });
  it('validates query: missing/invalid dates, reversed range, unknown params, bad card id, bad currency', async () => {
    const h = await seeded();
    const bad = [{}, { from: '2026-12-01' }, q({ from: 'x' }), q({ from: '2026-12-31', to: '2026-12-01' }), q({ extra: '1' }), q({ cardId: 'bad id!' }), q({ currency: 'XXX' })];
    for (const query of bad) expect((await h.call({ path: '/v1/audit/charges', query })).status, JSON.stringify(query)).toBe(400);
  });
  it('a reversal linked to a missing or other-tenant entry is rejected on write', async () => {
    const h = harness();
    const cardId = uuid();
    await push(h, [upsert('creditCard', cardId, card())]);
    const r = await push(h, [upsert('cardTransaction', uuid(), entry(cardId, { kind: 'reversal', provenance: 'verified', linkedEntryId: 'does-not-exist' }))]);
    expect(r.body.results[0].error.code).toBe('REFERENCE_NOT_FOUND');
  });
});

describe('plan preview', () => {
  it('returns 501 (not mock success) after auth+scope checks', async () => {
    const h = harness();
    const r = await h.call({ method: 'POST', path: '/v1/plan/preview', body: {} });
    expect(r.status).toBe(501);
    expect(r.body.error.code).toBe('NOT_IMPLEMENTED');
    expect((await h.call({ method: 'POST', path: '/v1/plan/preview', sub: null })).status).toBe(401);
  });
});

export { ALICE };
