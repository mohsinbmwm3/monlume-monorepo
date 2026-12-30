import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { card, del, harness, push, upsert } from '../helpers.js';

const fx = join(dirname(fileURLToPath(import.meta.url)), '..', 'fixtures', 'ios');
const golden = JSON.parse(readFileSync(join(fx, 'golden-statements.json'), 'utf8')) as { statements: any[] };
const expected = JSON.parse(readFileSync(join(fx, 'golden-expected.json'), 'utf8')) as Record<string, any>;

/** Converts an iOS-contract statement (JSON numbers, `demo` provenance) to the backend wire format (decimal strings, non-demo). */
const toWire = (s: any) => ({
  cardId: s.cardId, currency: 'INR', periodStart: s.periodStart, periodEnd: s.periodEnd, dueDate: s.dueDate,
  openingMinor: String(s.openingMinor), printedClosingMinor: String(s.printedClosingMinor), sourceId: s.sourceId, provenance: s.provenance === 'demo' ? 'manual' : s.provenance,
  lines: s.lines.map((l: any) => ({ ...l, amountMinor: String(l.amountMinor), provenance: l.provenance === 'demo' ? 'manual' : l.provenance })),
});

async function loadGolden(h = harness()) {
  const cards = [...new Set(golden.statements.map((s) => s.cardId))];
  const r1 = await push(h, cards.map((c) => upsert('creditCard', c, card({ name: c }))));
  expect(r1.body.results.every((x: any) => x.status === 'accepted')).toBe(true);
  const r2 = await push(h, golden.statements.map((s) => upsert('statement', s.id, toWire(s))));
  expect(r2.body.results.map((x: any) => x.error?.code ?? x.status)).toEqual(Array(golden.statements.length).fill('accepted'));
  return h;
}

describe('iOS golden fixtures through the HTTP API', () => {
  it('GET /v1/reconciliation reproduces every expected statement result', async () => {
    const h = await loadGolden();
    const res = (await h.call({ path: '/v1/reconciliation' })).body.results as any[];
    expect(res).toHaveLength(Object.keys(expected.reconciliation).length);
    for (const r of res) {
      const e = expected.reconciliation[r.statementId];
      expect(r.status, r.statementId).toBe(e.status);
      expect(r.computedClosingMinor).toBe(String(e.computedClosingMinor));
      expect(r.differenceMinor).toBe(String(e.differenceMinor));
      expect(r.openingDifferenceMinor).toBe(e.openingDifferenceMinor === null ? null : String(e.openingDifferenceMinor));
      expect(r.gapDifferenceMinor).toBe(e.gapDifferenceMinor === null ? null : String(e.gapDifferenceMinor));
      expect(r.missingMonthsBefore).toBe(e.missingMonthsBefore);
      expect(r.estimatedLineCount).toBe(e.estimatedLineCount);
    }
  });
  const scenarios: [string, Record<string, string>][] = [
    ['lifetime', {}], ['dec2026', { from: '2026-12-01', to: '2026-12-31' }], ['nov2026', { from: '2026-11-01', to: '2026-11-30' }],
    ['q4_2026', { from: '2026-10-01', to: '2026-12-31' }], ['aurora_lifetime', { cardId: 'card-aurora' }],
  ];
  it.each(scenarios)('GET /v1/cost-of-credit matches the iOS expectation: %s', async (name, query) => {
    const h = await loadGolden();
    const c = (await h.call({ path: '/v1/cost-of-credit', query })).body;
    const e = expected[name];
    expect(c.charges).toEqual({ interestMinor: String(e.interestMinor), feesMinor: String(e.feesMinor), taxesMinor: String(e.taxesMinor), reversalsMinor: String(e.reversalsMinor), netMinor: String(e.netMinor) });
    expect(c.confirmedPaymentsMinor).toBe(String(e.confirmedPaymentsMinor));
    expect(c.purchasesMinor).toBe(String(e.purchasesMinor));
    expect(c.duplicatesExcluded).toBe(e.duplicatesExcluded);
    expect(Object.fromEntries(c.byCategory.map((x: any) => [x.category, Number(x.amountMinor)]))).toEqual(e.byCategoryMinor);
    expect(Object.fromEntries(c.byCard.map((x: any) => [x.cardId, Number(x.netMinor)]))).toEqual(e.byCardNetMinor);
  });
  it('future EMI principal comes from the latest card snapshot; unknown is reported, never zero', async () => {
    const h = await loadGolden();
    await push(h, [upsert('cardSnapshot', 'snap-a', { cardId: 'card-aurora', currency: 'INR', futureEmiPrincipalMinor: '123456', asOf: '2026-12-30T00:00:00Z', provenance: 'manual' })]);
    const c = (await h.call({ path: '/v1/cost-of-credit' })).body;
    expect(c.futureEmiPrincipalMinor).toBe('123456');
    expect(c.futureEmiPrincipalComplete).toBe(false);
    expect(c.futureEmiPrincipalCompleteness).toEqual({ knownCards: 1, unknownCards: 3 });
    const one = (await h.call({ path: '/v1/cost-of-credit', query: { cardId: 'card-aurora' } })).body;
    expect(one.futureEmiPrincipalComplete).toBe(true);
  });
  it('groupBy buckets by statement period and validates parameters', async () => {
    const h = await loadGolden();
    const m = (await h.call({ path: '/v1/cost-of-credit', query: { groupBy: 'month' } })).body.byBucket;
    expect(m.map((b: any) => b.start)).toEqual(['2026-10-01', '2026-11-01', '2026-12-01']);
    const q = (await h.call({ path: '/v1/cost-of-credit', query: { groupBy: 'quarter' } })).body.byBucket;
    expect(q.map((b: any) => b.start)).toEqual(['2026-10-01']);
    for (const query of [{ groupBy: 'week' }, { from: 'x' }, { cardId: 'bad id' }, { extra: '1' }]) expect((await h.call({ path: '/v1/cost-of-credit', query })).status).toBe(400);
  });
  it('an empty account yields zeros, not errors', async () => {
    const h = harness();
    const c = (await h.call({ path: '/v1/cost-of-credit' })).body;
    expect(c.charges.netMinor).toBe('0');
    expect(c.statementCount).toBe(0);
    expect((await h.call({ path: '/v1/reconciliation' })).body.results).toEqual([]);
  });
});

describe('statement records are immutable source data and validated on ingest', () => {
  const stmt = (over: Record<string, unknown> = {}) => ({ ...toWire(golden.statements[0]), ...over });
  const setup = async () => {
    const h = harness();
    await push(h, [upsert('creditCard', 'card-aurora', card())]);
    return h;
  };
  it('accepts one, then refuses edits (a correction record is the way), duplicates for the same period, and allows delete', async () => {
    const h = await setup();
    expect((await push(h, [upsert('statement', 'stmt-1', stmt())])).body.results[0].status).toBe('accepted');
    const edit = await push(h, [upsert('statement', 'stmt-1', stmt({ printedClosingMinor: '1' }), 1)]);
    expect(edit.body.results[0].error.code).toBe('IMMUTABLE_RECORD');
    const dup = await push(h, [upsert('statement', 'stmt-2', stmt())]);
    expect(dup.body.results[0].error.code).toBe('DUPLICATE_STATEMENT');
    const corr = await push(h, [upsert('correction', 'corr-1', { statementId: 'stmt-1', lineId: golden.statements[0].lines[0].id, field: 'category', value: 'otherFee', reason: 'Mis-read', createdAt: '2026-12-30T00:00:00Z' })]);
    expect(corr.body.results[0].status).toBe('accepted');
    const badCorr = await push(h, [upsert('correction', 'corr-2', { statementId: 'stmt-1', lineId: 'nope', field: 'category', value: 'x', reason: 'r', createdAt: '2026-12-30T00:00:00Z' })]);
    expect(badCorr.body.results[0].error.code).toBe('REFERENCE_NOT_FOUND');
    expect((await push(h, [del('statement', 'stmt-1', 1)])).body.results[0].status).toBe('accepted');
    expect((await push(h, [upsert('statement', 'stmt-3', stmt())])).body.results[0].status).toBe('accepted'); // period free again
  });
  const cases: [string, (s: any) => any][] = [
    ['periodStart after periodEnd', (s) => ({ ...s, periodStart: '2027-01-01' })],
    ['line outside the statement window', (s) => ({ ...s, lines: [{ ...s.lines[0], date: '2030-01-01' }, ...s.lines.slice(1)] })],
    ['duplicate line id', (s) => ({ ...s, lines: [s.lines[0], s.lines[0]] })],
    ['line with another card id', (s) => ({ ...s, lines: [{ ...s.lines[0], cardId: 'card-other' }] })],
    ['zero line amount', (s) => ({ ...s, lines: [{ ...s.lines[0], amountMinor: '0' }] })],
    ['negative line amount', (s) => ({ ...s, lines: [{ ...s.lines[0], amountMinor: '-5' }] })],
    ['unknown category', (s) => ({ ...s, lines: [{ ...s.lines[0], category: 'cashback' }] })],
    ['linked line not in statement', (s) => ({ ...s, lines: [{ ...s.lines[0], linkedLineId: 'ghost' }] })],
    ['too many lines', (s) => ({ ...s, lines: Array.from({ length: 251 }, (_, i) => ({ ...s.lines[0], id: `l${i}` })) })],
    ['unknown field', (s) => ({ ...s, rawPdfBase64: 'AAAA' })],
    ['amount above iOS maxInput', (s) => ({ ...s, openingMinor: '100000000000001' })],
  ];
  it.each(cases)('rejects: %s', async (_n, mutate) => {
    const h = await setup();
    const r = await push(h, [upsert('statement', 'stmt-x', mutate(stmt()))]);
    expect(r.body.results[0].status).toBe('invalid');
    expect(r.body.results[0].error.code).toBe('INVALID_DATA');
  });
  it('requires the card to exist in the same tenant and the same currency', async () => {
    const h = harness();
    expect((await push(h, [upsert('statement', 'stmt-1', stmt())])).body.results[0].error.code).toBe('REFERENCE_NOT_FOUND');
    await push(h, [upsert('creditCard', 'card-aurora', card())]);
    expect((await push(h, [upsert('statement', 'stmt-1', stmt({ currency: 'USD' }))])).body.results[0].error.code).toBe('CURRENCY_MISMATCH');
  });
  it('a second tenant cannot attach a statement to the first tenant’s card', async () => {
    const h = await setup();
    const r = await push(h, [upsert('statement', 'stmt-1', stmt())], 'test-bob-000001');
    expect(r.body.results[0].error.code).toBe('REFERENCE_NOT_FOUND');
  });
  it('USD statements are never summed into INR cost of credit', async () => {
    const h = harness();
    await push(h, [upsert('creditCard', 'card-aurora', card()), upsert('creditCard', 'card-usd', card({ currency: 'USD' }))]);
    const usd = { ...stmt(), cardId: 'card-usd', currency: 'USD', lines: stmt().lines.map((l: any) => ({ ...l, cardId: 'card-usd' })) };
    await push(h, [upsert('statement', 'stmt-1', stmt()), upsert('statement', 'stmt-usd', usd)]);
    const c = (await h.call({ path: '/v1/cost-of-credit' })).body;
    expect(c.excludedCurrencies).toEqual(['USD']);
    const debits = ['financeInterest', 'lateFee', 'emiProcessingFee', 'annualFee', 'forexMarkup', 'otherFee', 'gst'];
    const sum = (cats: string[]) => golden.statements[0].lines.filter((l: any) => cats.includes(l.category)).reduce((a: number, l: any) => a + l.amountMinor, 0);
    const inrOnly = sum(debits) - sum(['reversal']);
    expect(Number(c.charges.netMinor)).toBe(inrOnly);
  });
});
