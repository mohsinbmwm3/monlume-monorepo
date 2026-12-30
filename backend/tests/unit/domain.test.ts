import { describe, expect, it } from 'vitest';
import { cardExposure, summarizeLimitGroups, latestSnapshot, type SnapshotInfo } from '../../src/domain/cards.js';
import { chargesBreakdown, type TxnInfo } from '../../src/domain/charges.js';
import { holdingReturn } from '../../src/domain/wealth.js';

const stmt = (o: Partial<SnapshotInfo> = {}): SnapshotInfo => ({
  recordId: 's1', cardId: 'c1', currency: 'INR', asOf: '2026-12-30T00:00:00Z',
  creditLimitMinor: 1000000n, remainingBilledMinor: 100000n, postedUnbilledMinor: 50000n, futureEmiPrincipalMinor: 200000n, ...o,
});

describe('card exposure', () => {
  it('sums billed + unbilled + future EMI and excludes pending', () => {
    const e = cardExposure('c1', stmt({ pendingMinor: 999999n }));
    expect(e.exposureMinor).toBe(350000n);
    expect(e.pendingMinor).toBe(999999n);
    expect(e.estimatedUtilizationBps).toBe(3500n);
    expect(e.complete).toBe(true);
  });
  it('unknown component is not zero: exposure null, known part reported', () => {
    const e = cardExposure('c1', stmt({ futureEmiPrincipalMinor: undefined }));
    expect(e.exposureMinor).toBeNull();
    expect(e.knownPartMinor).toBe(150000n);
    expect(e.missingComponents).toEqual(['futureEmiPrincipal']);
    expect(e.estimatedUtilizationBps).toBeNull();
  });
  it('keeps issuer utilization separate from the estimate', () => {
    const e = cardExposure('c1', stmt({ issuerStatedOutstandingMinor: 400000n }));
    expect(e.issuerUtilizationBps).toBe(4000n);
    expect(e.estimatedUtilizationBps).toBe(3500n);
  });
  it('unknown limit gives no utilization (never a division by zero or a zero limit)', () => {
    const e = cardExposure('c1', stmt({ creditLimitMinor: undefined }));
    expect(e.exposureMinor).toBe(350000n);
    expect(e.estimatedUtilizationBps).toBeNull();
    expect(e.creditLimitMinor).toBeNull();
  });
  it('no snapshot → everything unknown', () => {
    const e = cardExposure('c1', null);
    expect(e.exposureMinor).toBeNull();
    expect(e.complete).toBe(false);
  });
  it('shared limit is counted once while exposures add', () => {
    const a = stmt({ recordId: 'sa', cardId: 'a' });
    const b = stmt({ recordId: 'sb', cardId: 'b', remainingBilledMinor: 0n, postedUnbilledMinor: 0n, futureEmiPrincipalMinor: 100000n });
    const cards = [{ recordId: 'a', currency: 'INR' as const, limitGroupId: 'g' }, { recordId: 'b', currency: 'INR' as const, limitGroupId: 'g' }];
    const ex = new Map([['a', cardExposure('a', a)], ['b', cardExposure('b', b)]]);
    const [g] = summarizeLimitGroups(cards, ex, new Map([['a', a], ['b', b]]));
    expect(g!.creditLimitMinor).toBe(1000000n);
    expect(g!.exposureMinor).toBe(450000n);
    expect(g!.estimatedUtilizationBps).toBe(4500n);
  });
  it('picks latest statement deterministically', () => {
    const l = latestSnapshot([stmt({ recordId: 'a', asOf: '2026-01-01T00:00:00Z' }), stmt({ recordId: 'b', asOf: '2026-02-01T00:00:00Z' })]);
    expect(l?.recordId).toBe('b');
  });
});

const tx = (o: Partial<TxnInfo> & { recordId: string; kind: TxnInfo['kind'] }): TxnInfo => ({
  cardId: 'c1', amountMinor: 1000n, currency: 'INR', date: '2026-12-10', title: 'x', provenance: 'manual', ...o,
});
const q = { cardId: 'c1', from: '2026-12-01', to: '2026-12-31', currency: 'INR' as const };
const codes = (b: ReturnType<typeof chargesBreakdown>) => b.warnings.map((w) => w.code).sort();

describe('charges', () => {
  it('= billed interest + fees + taxes – verified reversals; billed ≠ paid', () => {
    const b = chargesBreakdown([
      tx({ recordId: 'i', kind: 'interest', amountMinor: 8000n, paidOn: '2026-12-20', status: 'billed' }),
      tx({ recordId: 'f', kind: 'fee', amountMinor: 5900n }), // iOS entries have no status: treated as billed
      tx({ recordId: 't', kind: 'tax', amountMinor: 1000n }),
      tx({ recordId: 'r', kind: 'reversal', amountMinor: 5900n, provenance: 'verified', linkedEntryId: 'f', status: 'posted' }),
    ], q);
    expect(b.grossChargesMinor).toBe(14900n);
    expect(b.verifiedReversalsMinor).toBe(5900n);
    expect(b.netChargesMinor).toBe(9000n);
    expect(b.confirmedPaidMinor).toBe(8000n);
    expect(b.billedNotConfirmedPaidMinor).toBe(6900n);
    expect(b.warnings).toEqual([]);
  });
  it('ignores purchase refunds, pending/posted charges, other cards, other currencies and out-of-range dates', () => {
    const b = chargesBreakdown([
      tx({ recordId: 'a', kind: 'refund' }), tx({ recordId: 'b', kind: 'fee', status: 'pending' }), tx({ recordId: 'b2', kind: 'fee', status: 'posted' }),
      tx({ recordId: 'c', kind: 'fee', cardId: 'other' }), tx({ recordId: 'd', kind: 'fee', date: '2027-02-01' }), tx({ recordId: 'e', kind: 'fee', currency: 'USD' }),
    ], q);
    expect(b.grossChargesMinor).toBe(0n);
  });
  it('does not subtract unverified, broken-link, other-card or non-charge-linked reversals', () => {
    const b = chargesBreakdown([
      tx({ recordId: 'f', kind: 'fee', amountMinor: 5000n }), tx({ recordId: 'p', kind: 'purchase' }), tx({ recordId: 'o', kind: 'fee', cardId: 'other' }),
      tx({ recordId: 'r1', kind: 'reversal', provenance: 'manual' }),
      tx({ recordId: 'r2', kind: 'reversal', provenance: 'verified', linkedEntryId: 'missing' }),
      tx({ recordId: 'r3', kind: 'reversal', provenance: 'verified', linkedEntryId: 'p' }),
      tx({ recordId: 'r4', kind: 'reversal', provenance: 'verified', linkedEntryId: 'o' }),
    ], q);
    expect(b.netChargesMinor).toBe(5000n);
    expect(codes(b)).toEqual(['REVERSAL_LINK_BROKEN', 'REVERSAL_LINK_BROKEN', 'REVERSAL_LINK_INVALID_TARGET', 'REVERSAL_UNVERIFIED']);
  });
  it('caps reversals at the charge they reverse (no negative cost from a double-posted reversal) and reports the excess', () => {
    const b = chargesBreakdown([
      tx({ recordId: 'f', kind: 'fee', amountMinor: 5000n }),
      tx({ recordId: 'r1', kind: 'reversal', amountMinor: 3000n, provenance: 'verified', linkedEntryId: 'f' }),
      tx({ recordId: 'r2', kind: 'reversal', amountMinor: 3000n, provenance: 'verified', linkedEntryId: 'f' }),
      tx({ recordId: 'r3', kind: 'reversal', amountMinor: 1n, provenance: 'verified', linkedEntryId: 'f' }),
    ], q);
    expect(b.verifiedReversalsMinor).toBe(5000n); // 3000 + 2000 (capped) + 0
    expect(b.netChargesMinor).toBe(0n);
    expect(codes(b)).toEqual(['REVERSAL_EXCEEDS_CHARGE', 'REVERSAL_EXCEEDS_CHARGE']);
  });
  it('an unlinked verified reversal still subtracts but is flagged; net below zero is flagged', () => {
    const b = chargesBreakdown([tx({ recordId: 'f', kind: 'fee', amountMinor: 100n }), tx({ recordId: 'r', kind: 'reversal', amountMinor: 250n, provenance: 'verified' })], q);
    expect(b.netChargesMinor).toBe(-150n);
    expect(codes(b)).toEqual(['NET_CHARGES_NEGATIVE', 'REVERSAL_UNLINKED']);
  });
  it('possible duplicate charges are all counted (nothing dropped silently) and flagged with their ids', () => {
    const b = chargesBreakdown([
      tx({ recordId: 'a', kind: 'fee', title: 'Late  FEE' }), tx({ recordId: 'b', kind: 'fee', title: 'late fee' }), tx({ recordId: 'c', kind: 'fee', title: 'other', date: '2026-12-11' }),
    ], q);
    expect(b.feesMinor).toBe(3000n);
    expect(b.warnings).toEqual([{ code: 'POSSIBLE_DUPLICATE_CHARGE', recordIds: ['a', 'b'] }]);
  });
});

describe('returns', () => {
  it('absolute return and XIRR for a single-year doubling', () => {
    const r = holdingReturn([{ date: '2025-12-30', amountMinor: -100000n }], 110000n, '2026-12-30', true);
    expect(r.absoluteReturnBps).toBe(1000n);
    expect(r.xirrBps).toBe(1000n);
  });
  it('no XIRR unless flows are declared complete', () => {
    const r = holdingReturn([{ date: '2025-12-30', amountMinor: -100000n }], 110000n, '2026-12-30', false);
    expect(r.xirrBps).toBeNull();
    expect(r.absoluteReturnBps).toBe(1000n);
  });
  it('null returns with nothing invested', () => {
    const r = holdingReturn([], 5000n, '2026-12-30', true);
    expect(r.absoluteReturnBps).toBeNull();
    expect(r.xirrBps).toBeNull();
  });
});
