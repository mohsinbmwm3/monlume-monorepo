import type { Currency } from './money.js';

export type TxnKind = 'purchase' | 'refund' | 'payment' | 'interest' | 'fee' | 'tax' | 'feeReversal';
export type TxnStatus = 'pending' | 'posted' | 'billed';

export interface TxnInfo {
  recordId: string;
  cardId: string;
  kind: TxnKind;
  amountMinor: bigint; // positive magnitude; direction comes from kind
  currency: Currency;
  date: string; // ISO business date
  status: TxnStatus;
  paidOn?: string | undefined;
  linkedRecordId?: string | undefined;
  verified?: boolean | undefined;
}

export interface ChargeWarning {
  code: 'REVERSAL_LINK_BROKEN' | 'REVERSAL_UNVERIFIED' | 'REVERSAL_LINK_INVALID_TARGET';
  recordId: string;
}

export interface ChargesBreakdown {
  cardId: string | null;
  from: string;
  to: string;
  currency: Currency;
  interestMinor: bigint;
  feesMinor: bigint;
  taxesMinor: bigint;
  /** Billed interest + fees + linked taxes. */
  grossChargesMinor: bigint;
  verifiedReversalsMinor: bigint;
  /** gross – verified reversals. */
  netChargesMinor: bigint;
  /** Portion of billed charges with a confirmed paid date (billed is not paid). */
  confirmedPaidMinor: bigint;
  billedNotConfirmedPaidMinor: bigint;
  references: { charges: string[]; reversals: string[]; unverifiedReversals: string[] };
  warnings: ChargeWarning[];
}

const CHARGE_KINDS = new Set<TxnKind>(['interest', 'fee', 'tax']);

/**
 * Charges = billed interest + fees + taxes – verified charge reversals.
 * Refunds of purchases are not charge reversals and are ignored. Reversals count only when
 * explicitly verified and, if linked, when the link points to an existing charge in scope data.
 * Pending/posted (not yet billed) charges are excluded.
 */
export function chargesBreakdown(
  all: readonly TxnInfo[],
  opts: { cardId: string | null; from: string; to: string; currency: Currency },
): ChargesBreakdown {
  const byId = new Map(all.map((t) => [t.recordId, t]));
  const inScope = all.filter(
    (t) =>
      t.currency === opts.currency &&
      (opts.cardId === null || t.cardId === opts.cardId) &&
      t.date >= opts.from &&
      t.date <= opts.to,
  );
  let interest = 0n;
  let fees = 0n;
  let taxes = 0n;
  let paid = 0n;
  let reversals = 0n;
  const refs = { charges: [] as string[], reversals: [] as string[], unverifiedReversals: [] as string[] };
  const warnings: ChargeWarning[] = [];

  for (const t of [...inScope].sort((a, b) => (a.recordId < b.recordId ? -1 : 1))) {
    if (CHARGE_KINDS.has(t.kind) && t.status === 'billed') {
      if (t.kind === 'interest') interest += t.amountMinor;
      else if (t.kind === 'fee') fees += t.amountMinor;
      else taxes += t.amountMinor;
      if (t.paidOn !== undefined) paid += t.amountMinor;
      refs.charges.push(t.recordId);
    } else if (t.kind === 'feeReversal') {
      if (t.verified !== true) {
        warnings.push({ code: 'REVERSAL_UNVERIFIED', recordId: t.recordId });
        refs.unverifiedReversals.push(t.recordId);
        continue;
      }
      if (t.linkedRecordId !== undefined) {
        const target = byId.get(t.linkedRecordId);
        if (!target) {
          warnings.push({ code: 'REVERSAL_LINK_BROKEN', recordId: t.recordId });
          refs.unverifiedReversals.push(t.recordId);
          continue;
        }
        if (!CHARGE_KINDS.has(target.kind)) {
          warnings.push({ code: 'REVERSAL_LINK_INVALID_TARGET', recordId: t.recordId });
          refs.unverifiedReversals.push(t.recordId);
          continue;
        }
      }
      reversals += t.amountMinor;
      refs.reversals.push(t.recordId);
    }
  }
  const gross = interest + fees + taxes;
  return {
    cardId: opts.cardId,
    from: opts.from,
    to: opts.to,
    currency: opts.currency,
    interestMinor: interest,
    feesMinor: fees,
    taxesMinor: taxes,
    grossChargesMinor: gross,
    verifiedReversalsMinor: reversals,
    netChargesMinor: gross - reversals,
    confirmedPaidMinor: paid,
    billedNotConfirmedPaidMinor: gross - paid,
    references: refs,
    warnings,
  };
}
