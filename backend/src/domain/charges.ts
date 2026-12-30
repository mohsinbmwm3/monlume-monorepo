import type { Currency } from './money.js';

/** Ledger-entry charge audit (iOS `LedgerEntry`). The statement-based engine is in statements.ts. */
export type TxnKind = 'purchase' | 'interest' | 'fee' | 'tax' | 'reversal' | 'payment' | 'emiConversion' | 'refund';
export type TxnStatus = 'pending' | 'posted' | 'billed';

export interface TxnInfo {
  recordId: string;
  cardId: string;
  kind: TxnKind;
  amountMinor: bigint; // positive magnitude; direction comes from kind
  currency: Currency;
  date: string; // ISO business date
  title: string;
  provenance: string;
  /** Absent on iOS ledger entries; absent means billed (statement-derived). */
  status?: TxnStatus | undefined;
  paidOn?: string | undefined;
  linkedEntryId?: string | undefined;
}

export type ChargeWarningCode =
  | 'REVERSAL_LINK_BROKEN'
  | 'REVERSAL_UNVERIFIED'
  | 'REVERSAL_LINK_INVALID_TARGET'
  | 'REVERSAL_EXCEEDS_CHARGE'
  | 'REVERSAL_UNLINKED'
  | 'POSSIBLE_DUPLICATE_CHARGE'
  | 'NET_CHARGES_NEGATIVE';
export interface ChargeWarning {
  code: ChargeWarningCode;
  recordIds: string[];
}

export interface ChargesBreakdown {
  cardId: string | null;
  from: string;
  to: string;
  currency: Currency;
  interestMinor: bigint;
  feesMinor: bigint;
  taxesMinor: bigint;
  /** Billed interest + fees + taxes. */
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
const isBilled = (t: TxnInfo) => t.status === undefined || t.status === 'billed';
const normTitle = (s: string) => s.toLowerCase().split(/\s+/).filter(Boolean).join(' ');

/**
 * Charges = billed interest + fees + taxes – verified reversals.
 * - Refunds of purchases are not charge reversals and are ignored.
 * - A reversal counts only when its provenance is `verified`; a link, when present, must point to an
 *   existing charge of the same card; the total reversed against one charge never exceeds that charge
 *   (excess is reported, not subtracted). Unlinked verified reversals subtract in full but are flagged.
 * - Pending/posted (not yet billed) charges are excluded.
 * - Possible duplicate charges (same card, date, amount, kind, title) are all counted and flagged;
 *   records are never dropped silently.
 */
export function chargesBreakdown(
  all: readonly TxnInfo[],
  opts: { cardId: string | null; from: string; to: string; currency: Currency },
): ChargesBreakdown {
  const byId = new Map(all.map((t) => [t.recordId, t]));
  const inScope = all
    .filter((t) => t.currency === opts.currency && (opts.cardId === null || t.cardId === opts.cardId) && t.date >= opts.from && t.date <= opts.to)
    .sort((a, b) => (a.recordId < b.recordId ? -1 : 1));
  let interest = 0n, fees = 0n, taxes = 0n, paid = 0n, reversals = 0n;
  const refs = { charges: [] as string[], reversals: [] as string[], unverifiedReversals: [] as string[] };
  const warnings: ChargeWarning[] = [];
  const warn = (code: ChargeWarningCode, ids: string[]) => warnings.push({ code, recordIds: ids });
  const reversedSoFar = new Map<string, bigint>();

  const chargeGroups = new Map<string, string[]>();
  for (const t of inScope) {
    if (CHARGE_KINDS.has(t.kind) && isBilled(t)) {
      if (t.kind === 'interest') interest += t.amountMinor;
      else if (t.kind === 'fee') fees += t.amountMinor;
      else taxes += t.amountMinor;
      if (t.paidOn !== undefined) paid += t.amountMinor;
      refs.charges.push(t.recordId);
      const k = `${t.cardId}|${t.date}|${t.amountMinor}|${t.kind}|${normTitle(t.title)}`;
      chargeGroups.set(k, [...(chargeGroups.get(k) ?? []), t.recordId]);
    } else if (t.kind === 'reversal') {
      if (t.provenance !== 'verified') {
        warn('REVERSAL_UNVERIFIED', [t.recordId]);
        refs.unverifiedReversals.push(t.recordId);
        continue;
      }
      let amount = t.amountMinor;
      if (t.linkedEntryId !== undefined) {
        const target = byId.get(t.linkedEntryId);
        if (!target || target.cardId !== t.cardId) { warn('REVERSAL_LINK_BROKEN', [t.recordId]); refs.unverifiedReversals.push(t.recordId); continue; }
        if (!CHARGE_KINDS.has(target.kind)) { warn('REVERSAL_LINK_INVALID_TARGET', [t.recordId]); refs.unverifiedReversals.push(t.recordId); continue; }
        const used = reversedSoFar.get(target.recordId) ?? 0n;
        const room = target.amountMinor - used;
        if (amount > room) {
          warn('REVERSAL_EXCEEDS_CHARGE', [t.recordId, target.recordId]);
          amount = room > 0n ? room : 0n;
        }
        reversedSoFar.set(target.recordId, used + amount);
      } else {
        warn('REVERSAL_UNLINKED', [t.recordId]);
      }
      reversals += amount;
      refs.reversals.push(t.recordId);
    }
  }
  for (const ids of chargeGroups.values()) if (ids.length > 1) warn('POSSIBLE_DUPLICATE_CHARGE', ids);
  const gross = interest + fees + taxes;
  if (reversals > gross) warn('NET_CHARGES_NEGATIVE', []);
  return {
    cardId: opts.cardId, from: opts.from, to: opts.to, currency: opts.currency,
    interestMinor: interest, feesMinor: fees, taxesMinor: taxes, grossChargesMinor: gross,
    verifiedReversalsMinor: reversals, netChargesMinor: gross - reversals,
    confirmedPaidMinor: paid, billedNotConfirmedPaidMinor: gross - paid, references: refs, warnings,
  };
}
