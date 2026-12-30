import { existsSync, readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { costOfCredit, reconcile, deduplicate, type Stmt } from '../../src/domain/statements.js';

const here = dirname(fileURLToPath(import.meta.url));
const fx = join(here, '..', 'fixtures', 'ios');
const read = (f: string) => JSON.parse(readFileSync(join(fx, f), 'utf8'));
// Canonical fixtures live in the monorepo's contracts/ directory. When this backend is checked out on its own they are absent and the drift check is skipped.
const iosDir = join(here, '..', '..', '..', 'contracts', 'fixtures');

const raw = read('golden-statements.json') as { statements: any[] };
const expected = read('golden-expected.json') as Record<string, any>;
const big = (n: number) => BigInt(n);
const statements: Stmt[] = raw.statements.map((s) => ({
  id: s.id, cardId: s.cardId, periodStart: s.periodStart, periodEnd: s.periodEnd, dueDate: s.dueDate ?? undefined,
  openingMinor: big(s.openingMinor), printedClosingMinor: big(s.printedClosingMinor), sourceId: s.sourceId, provenance: s.provenance,
  lines: s.lines.map((l: any) => ({ ...l, amountMinor: big(l.amountMinor), linkedLineId: l.linkedLineId ?? undefined })),
}));
const cards = [...new Set(statements.map((s) => s.cardId))].map((cardId) => ({ cardId, futureEmiPrincipalMinor: null }));

describe.skipIf(!existsSync(iosDir))('fixtures match the monorepo contracts/ directory', () => {
  it.each(['golden-statements.json', 'golden-expected.json'])('%s has not drifted', (f) => {
    expect(readFileSync(join(iosDir, f), 'utf8')).toBe(readFileSync(join(fx, f), 'utf8'));
  });
});

describe('TypeScript engine reproduces the iOS golden results', () => {
  it('reconciliation per statement', () => {
    const results = reconcile(statements);
    expect(results).toHaveLength(Object.keys(expected.reconciliation).length);
    for (const r of results) {
      const e = expected.reconciliation[r.statementId];
      expect(e, r.statementId).toBeDefined();
      expect({ status: r.status, computed: Number(r.computedClosingMinor), printed: Number(r.printedClosingMinor), diff: Number(r.differenceMinor), opening: r.openingDifferenceMinor === null ? null : Number(r.openingDifferenceMinor), missing: r.missingMonthsBefore, gap: r.gapDifferenceMinor === null ? null : Number(r.gapDifferenceMinor), est: r.estimatedLineCount })
        .toEqual({ status: e.status, computed: e.computedClosingMinor, printed: e.printedClosingMinor, diff: e.differenceMinor, opening: e.openingDifferenceMinor, missing: e.missingMonthsBefore, gap: e.gapDifferenceMinor, est: e.estimatedLineCount });
    }
  });
  const scenarios: [string, { from?: string; to?: string; cardId?: string }][] = [
    ['lifetime', {}],
    ['dec2026', { from: '2026-12-01', to: '2026-12-31' }],
    ['nov2026', { from: '2026-11-01', to: '2026-11-30' }],
    ['q4_2026', { from: '2026-10-01', to: '2026-12-31' }],
    ['aurora_lifetime', { cardId: 'card-aurora' }],
  ];
  it.each(scenarios)('cost of credit: %s', (name, q) => {
    const e = expected[name];
    const c = costOfCredit({ statements, cards, period: { from: q.from, to: q.to }, cardId: q.cardId });
    expect({
      interestMinor: Number(c.charges.interestMinor), feesMinor: Number(c.charges.feesMinor), taxesMinor: Number(c.charges.taxesMinor),
      reversalsMinor: Number(c.charges.reversalsMinor), netMinor: Number(c.charges.netMinor),
      confirmedPaymentsMinor: Number(c.confirmedPaymentsMinor), purchasesMinor: Number(c.purchasesMinor), duplicatesExcluded: c.duplicatesExcluded,
      byCategoryMinor: Object.fromEntries(c.byCategory.map((x) => [x.category, Number(x.amountMinor)])),
      byCardNetMinor: Object.fromEntries(c.byCard.map((x) => [x.cardId, Number(x.netMinor)])),
    }).toEqual(e);
  });
  it('documented highlights: lifetime net 6,768,800; Orbit Nov mismatch 150,000; Atlas Dec missing statement gap 730,000', () => {
    const r = Object.fromEntries(reconcile(statements).map((x) => [x.statementId, x]));
    expect(costOfCredit({ statements, cards, period: {} }).charges.netMinor).toBe(6_768_800n);
    expect(r['stmt-orbit-202611']).toMatchObject({ status: 'mismatch', differenceMinor: 150_000n });
    expect(r['stmt-atlas-202612']).toMatchObject({ status: 'missingStatement', gapDifferenceMinor: 730_000n, missingMonthsBefore: 1 });
    expect(r['stmt-orbit-202610']!.status).toBe('estimated');
  });
});

describe('engine rules from the iOS contract (section 7 behaviours)', () => {
  const base = statements.find((s) => s.id === 'stmt-aurora-202611')!;
  it('the same transaction on two different statements is excluded once; identical lines inside one statement are both kept', () => {
    const clone: Stmt = { ...base, id: 'stmt-copy', periodEnd: '2026-12-31', lines: base.lines.map((l) => ({ ...l, id: `${l.id}-c`, statementId: 'stmt-copy' })) };
    const d = deduplicate([base, clone]);
    expect(d.duplicates).toHaveLength(base.lines.length);
    const twice: Stmt = { ...base, lines: [...base.lines, ...base.lines.map((l) => ({ ...l, id: `${l.id}-x` }))] };
    expect(deduplicate([twice]).duplicates).toHaveLength(0);
  });
  it('opening balance changes do not change charges; adding a payment changes only confirmed payments', () => {
    const before = costOfCredit({ statements: [base], cards: [], period: {} });
    const opened = costOfCredit({ statements: [{ ...base, openingMinor: base.openingMinor + 999n }], cards: [], period: {} });
    expect(opened.charges).toEqual(before.charges);
    const pay = { ...base.lines[0]!, id: 'p-new', category: 'payment' as const, direction: 'credit' as const, amountMinor: 1234n, title: 'extra payment' };
    const paid = costOfCredit({ statements: [{ ...base, lines: [...base.lines, pay] }], cards: [], period: {} });
    expect(paid.charges).toEqual(before.charges);
    expect(paid.confirmedPaymentsMinor - before.confirmedPaymentsMinor).toBe(1234n);
  });
  it('a reversed custom range is tolerated; empty scope gives zeros and no review items', () => {
    const a = costOfCredit({ statements, cards: [], period: { from: '2026-12-31', to: '2026-12-01' } });
    const b = costOfCredit({ statements, cards: [], period: { from: '2026-12-01', to: '2026-12-31' } });
    expect(a.charges).toEqual(b.charges);
    const none = costOfCredit({ statements, cards: [], period: { from: '2020-01-01', to: '2020-01-31' } });
    expect(none.charges.netMinor).toBe(0n);
    expect(none.statementCount).toBe(0);
    expect(none.needsReviewCount).toBe(0);
  });
  it('outstanding uses each card’s latest printed closing regardless of period; future EMI unknown is reported, not zero', () => {
    const c = costOfCredit({ statements, cards: [{ cardId: 'card-aurora', futureEmiPrincipalMinor: 5000n }, { cardId: 'card-atlas', futureEmiPrincipalMinor: null }], period: { from: '2026-10-01', to: '2026-10-31' } });
    expect(c.futureEmiPrincipalMinor).toBe(5000n);
    expect(c.futureEmiPrincipalCompleteness).toEqual({ knownCards: 1, unknownCards: 1 });
    expect(c.outstandingMinor).toBe(11_000_000n + 4_200_000n + 3_800_000n + expectedOrbitDec());
  });
});
function expectedOrbitDec(): bigint {
  return statements.filter((s) => s.cardId === 'card-orbit').sort((a, b) => (a.periodEnd < b.periodEnd ? 1 : -1))[0]!.printedClosingMinor;
}
