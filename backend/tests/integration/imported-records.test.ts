import { describe, expect, it } from 'vitest';
import { ALICE, BOB, acct, card, harness, push, upsert, uuid } from '../helpers.js';

type Res = { status: string; error?: { code: string; issues?: { path: string }[] }; [k: string]: any };
const txn = (accountId: string, over: Record<string, unknown> = {}) => ({
  accountId, date: '2026-12-03', title: 'RENT TRANSFER', amountMinor: '3000000', direction: 'debit', provenance: 'verified', ...over,
});
const stmt = (cardId: string, over: Record<string, unknown> = {}) => ({
  cardId, periodStart: '2026-11-13', periodEnd: '2026-12-12', openingMinor: '0', printedClosingMinor: '0', sourceId: 'src-1', provenance: 'verified', lines: [], ...over,
});
const first = (r: { body: { results: Res[] } }): Res => r.body.results[0]!;

describe('imported records', () => {
  it('stores bank transactions, fills defaults and lets the category be edited', async () => {
    const h = harness(), a = uuid(), t = uuid();
    const r = await push(h, [upsert('bankAccount', a, acct()), upsert('bankTransaction', t, txn(a, { balanceAfterMinor: '-500' }))]);
    expect(r.body.results.map((x: Res) => x.status)).toEqual(['accepted', 'accepted']);
    expect(first(await push(h, [upsert('bankTransaction', t, txn(a, { category: 'Bills' }), 1)]))).toMatchObject({ status: 'accepted', version: 2 });
  });
  it('refuses a bank transaction without its account, for another tenant, or in another currency', async () => {
    const h = harness(), a = uuid();
    expect(first(await push(h, [upsert('bankTransaction', uuid(), txn(uuid()))])).error?.code).toBe('REFERENCE_NOT_FOUND');
    await push(h, [upsert('bankAccount', a, acct())], ALICE);
    expect(first(await push(h, [upsert('bankTransaction', uuid(), txn(a))], BOB)).error?.code).toBe('REFERENCE_NOT_FOUND');
    expect(first(await push(h, [upsert('bankTransaction', uuid(), txn(a, { currency: 'USD' }))])).error?.code).toBe('CURRENCY_MISMATCH');
  });
  it('refuses anything a statement or email should not send: account numbers, raw text, zero or signed amounts', async () => {
    const h = harness(), a = uuid();
    await push(h, [upsert('bankAccount', a, acct())]);
    for (const over of [{ accountNumber: '1234567890' }, { rawText: 'x' }, { amountMinor: '0' }, { amountMinor: '-1' }, { amountMinor: 5 }, { direction: 'in' }, { title: '' }]) {
      expect(first(await push(h, [upsert('bankTransaction', uuid(), txn(a, over))])).error?.code).toBe('INVALID_DATA');
    }
    const doc = { title: 'HSBC statement', statementDate: '2026-12-12' };
    for (const over of [{ provider: 'someone@example.test' }, { fileName: 'x.pdf' }, { messageId: 'm1' }, { importedAt: 'yesterday' }]) {
      expect(first(await push(h, [upsert('sourceDocument', uuid(), { ...doc, ...over })])).error?.code).toBe('INVALID_DATA');
    }
    expect(first(await push(h, [upsert('sourceDocument', uuid(), { ...doc, provider: 'gmail', importedAt: '2026-12-13T10:00:00Z', contentSha256: 'ab'.repeat(32) })])).status).toBe('accepted');
  });
  it('keeps printed statement details, and still accepts statements without them', async () => {
    const h = harness(), c = uuid();
    await push(h, [upsert('creditCard', c, card())]);
    const plain = await push(h, [upsert('statement', uuid(), stmt(c))]);
    expect(first(plain).status).toBe('accepted');
    const id = uuid();
    expect(first(await push(h, [upsert('statement', id, stmt(c, { periodEnd: '2026-12-13', minimumDueMinor: '10000', creditLimitMinor: '10000000', availableLimitMinor: '-250' }))])).status).toBe('accepted');
    expect(first(await push(h, [upsert('statement', uuid(), stmt(c, { periodEnd: '2026-12-14', minimumDueMinor: '-1' }))])).error?.code).toBe('INVALID_DATA');
  });
  it('tells clients what it accepts and allows for a year of statements', async () => {
    const me = await harness().call({ path: '/v1/me' });
    expect(me.body.capabilities).toMatchObject({ bankTransactions: true, statementDetails: true });
    // Four cards and two accounts, 80 rows each, for 12 months, with their statements and documents.
    expect(me.body.limits.maxRecords).toBeGreaterThan(6 * 80 * 12 + 6 * 12 * 2);
  });
});
