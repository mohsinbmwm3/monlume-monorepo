import { describe, expect, it } from 'vitest';
import { cardExposure, summarizeLimitGroups, latestStatement, type StatementInfo } from '../../src/domain/cards.js';
import { chargesBreakdown, type TxnInfo } from '../../src/domain/charges.js';
import { holdingReturn } from '../../src/domain/wealth.js';

const stmt = (o: Partial<StatementInfo> = {}): StatementInfo => ({
  recordId: 's1', cardId: 'c1', currency: 'INR', asOf: '2026-12-30T00:00:00Z', statementDate: '2026-12-15',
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
  it('no statement → everything unknown', () => {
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
    const l = latestStatement([stmt({ recordId: 'a', asOf: '2026-01-01T00:00:00Z' }), stmt({ recordId: 'b', asOf: '2026-02-01T00:00:00Z' })]);
    expect(l?.recordId).toBe('b');
  });
});

const tx = (o: Partial<TxnInfo> & { recordId: string; kind: TxnInfo['kind'] }): TxnInfo => ({
  cardId: 'c1', amountMinor: 1000n, currency: 'INR', date: '2026-12-10', status: 'billed', ...o,
});
const q = { cardId: 'c1', from: '2026-12-01', to: '2026-12-31', currency: 'INR' as const };

describe('charges', () => {
  it('= billed interest + fees + taxes – verified reversals; billed ≠ paid', () => {
    const b = chargesBreakdown([
      tx({ recordId: 'i', kind: 'interest', amountMinor: 8000n, paidOn: '2026-12-20' }),
      tx({ recordId: 'f', kind: 'fee', amountMinor: 5900n }),
      tx({ recordId: 't', kind: 'tax', amountMinor: 1000n }),
      tx({ recordId: 'r', kind: 'feeReversal', amountMinor: 5900n, verified: true, linkedRecordId: 'f', status: 'posted' }),
    ], q);
    expect(b.grossChargesMinor).toBe(14900n);
    expect(b.verifiedReversalsMinor).toBe(5900n);
    expect(b.netChargesMinor).toBe(9000n);
    expect(b.confirmedPaidMinor).toBe(8000n);
    expect(b.billedNotConfirmedPaidMinor).toBe(6900n);
  });
  it('ignores purchase refunds, pending charges, other cards, out-of-range dates', () => {
    const b = chargesBreakdown([
      tx({ recordId: 'a', kind: 'refund' }),
      tx({ recordId: 'b', kind: 'fee', status: 'pending' }),
      tx({ recordId: 'c', kind: 'fee', cardId: 'other' }),
      tx({ recordId: 'd', kind: 'fee', date: '2027-02-01' }),
    ], q);
    expect(b.grossChargesMinor).toBe(0n);
  });
  it('does not subtract unverified, broken-link or non-charge-linked reversals', () => {
    const b = chargesBreakdown([
      tx({ recordId: 'f', kind: 'fee', amountMinor: 5000n }),
      tx({ recordId: 'p', kind: 'purchase' }),
      tx({ recordId: 'r1', kind: 'feeReversal', verified: false }),
      tx({ recordId: 'r2', kind: 'feeReversal', verified: true, linkedRecordId: 'missing' }),
      tx({ recordId: 'r3', kind: 'feeReversal', verified: true, linkedRecordId: 'p' }),
    ], q);
    expect(b.netChargesMinor).toBe(5000n);
    expect(b.warnings.map((w) => w.code).sort()).toEqual(['REVERSAL_LINK_BROKEN', 'REVERSAL_LINK_INVALID_TARGET', 'REVERSAL_UNVERIFIED']);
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
