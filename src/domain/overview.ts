import type { StoredRecord } from '../repositories/types.js';
import { RECORD_SCHEMAS, type RecordKind } from '../sync/schemas.js';
import { cardExposure, latestSnapshot, summarizeLimitGroups, type CardInfo, type SnapshotInfo } from './cards.js';
import { chargesBreakdown, type ChargesBreakdown, type TxnInfo } from './charges.js';
import type { Currency } from './money.js';
import { costOfCredit, reconcile, type CardEmi, type Grouping, type Period, type Stmt } from './statements.js';
import { holdingReturn, type Flow } from './wealth.js';

export interface Warning {
  code: string;
  message: string;
  recordIds: string[];
}

type Data<K extends RecordKind> = ReturnType<(typeof RECORD_SCHEMAS)[K]['parse']>;
interface Typed<K extends RecordKind> {
  id: string;
  d: Data<K>;
}

/** Re-parses stored data (already validated on write); unparsable rows are skipped, never guessed. */
function typed<K extends RecordKind>(records: readonly StoredRecord[], kind: K): Typed<K>[] {
  const out: Typed<K>[] = [];
  for (const r of records) {
    if (r.kind !== kind || r.deleted || r.data === null) continue;
    const p = RECORD_SCHEMAS[kind].safeParse(r.data);
    if (p.success) out.push({ id: r.recordId, d: p.data as Data<K> });
  }
  return out.sort((a, b) => (a.id < b.id ? -1 : 1));
}

const big = (v: string | undefined): bigint | undefined => (v === undefined ? undefined : BigInt(v));
const str = (v: bigint | null): string | null => (v === null ? null : v.toString());

function latestBy<T>(items: T[], ts: (t: T) => string, tie: (t: T) => string): T | null {
  let best: T | null = null;
  for (const i of items) {
    if (best === null || ts(i) > ts(best) || (ts(i) === ts(best) && tie(i) > tie(best))) best = i;
  }
  return best;
}

const REPORT: Currency = 'INR';

export function buildOverview(records: readonly StoredRecord[], now: Date) {
  const warnings: Warning[] = [];
  const warn = (code: string, message: string, recordIds: string[]) => recordIds.length > 0 && warnings.push({ code, message, recordIds });

  const accounts = typed(records, 'bankAccount');
  const balances = typed(records, 'balanceSnapshot');
  const cards = typed(records, 'creditCard');
  const snapshots = typed(records, 'cardSnapshot');
  const loans = typed(records, 'loan');
  const holdings = typed(records, 'investmentHolding');
  const valuations = typed(records, 'valuationSnapshot');

  // ---- Cash ----
  const accountIds = new Set(accounts.map((a) => a.id));
  warn('ORPHAN_BALANCE_SNAPSHOT', 'Balance snapshots reference a missing account and were ignored', balances.filter((s) => !accountIds.has(s.d.accountId)).map((s) => s.id));
  const cashItems = [];
  const cashSources: string[] = [];
  let cashTotal = 0n;
  let cashComplete = true;
  const excluded: string[] = [];
  for (const a of accounts) {
    const own = balances.filter((s) => s.d.accountId === a.id);
    const ledger = latestBy(own.filter((s) => s.d.balanceType === 'ledger'), (s) => s.d.asOf, (s) => s.id);
    const chosen = ledger ?? latestBy(own, (s) => s.d.asOf, (s) => s.id);
    if (!chosen) {
      cashComplete = false;
      cashItems.push({ accountId: a.id, balanceMinor: null, balanceType: null, asOf: null, provenance: null, snapshotId: null });
      continue;
    }
    if (!ledger) warn('BALANCE_AVAILABLE_ONLY', 'Only an available balance exists; it is not a ledger balance', [a.id]);
    cashItems.push({ accountId: a.id, balanceMinor: chosen.d.balanceMinor, balanceType: chosen.d.balanceType, asOf: chosen.d.asOf, provenance: chosen.d.provenance, snapshotId: chosen.id });
    cashSources.push(chosen.id);
    if (chosen.d.currency !== REPORT) excluded.push(a.id);
    else cashTotal += BigInt(chosen.d.balanceMinor);
  }
  warn('CURRENCY_EXCLUDED', `Items not in ${REPORT} were excluded from totals (no FX rate supplied)`, excluded);
  warn('ACCOUNT_WITHOUT_BALANCE', 'Some accounts have no balance snapshot', cashItems.filter((i) => i.balanceMinor === null).map((i) => i.accountId));

  // ---- Cards ----
  const cardInfos: CardInfo[] = cards.map((c) => ({ recordId: c.id, currency: c.d.currency, limitGroupId: c.d.limitGroupId }));
  const cardIds = new Set(cards.map((c) => c.id));
  warn('ORPHAN_CARD_SNAPSHOT', 'Card snapshots reference a missing card and were ignored', snapshots.filter((s) => !cardIds.has(s.d.cardId)).map((s) => s.id));
  const snapInfo = (s: Typed<'cardSnapshot'>): SnapshotInfo => ({
    recordId: s.id, cardId: s.d.cardId, currency: s.d.currency, asOf: s.d.asOf, statementDate: s.d.statementDate,
    creditLimitMinor: big(s.d.creditLimitMinor), remainingBilledMinor: big(s.d.remainingBilledMinor), postedUnbilledMinor: big(s.d.postedUnbilledMinor),
    futureEmiPrincipalMinor: big(s.d.futureEmiPrincipalMinor), pendingMinor: big(s.d.pendingMinor), issuerStatedOutstandingMinor: big(s.d.issuerStatedOutstandingMinor),
  });
  const latestByCard = new Map<string, SnapshotInfo | null>();
  const exposures = new Map<string, ReturnType<typeof cardExposure>>();
  for (const c of cards) {
    const l = latestSnapshot(snapshots.filter((s) => s.d.cardId === c.id).map(snapInfo));
    latestByCard.set(c.id, l);
    exposures.set(c.id, cardExposure(c.id, l));
  }
  const groups = summarizeLimitGroups(cardInfos, exposures, latestByCard);
  warn('LIMIT_GROUP_MIXED_CURRENCY', 'Cards sharing a limit group use different currencies; the group is not totalled', groups.filter((g) => g.mixedCurrency).map((g) => g.groupId));
  let cardKnown = 0n;
  let cardsComplete = true;
  const cardItems = cards.map((c) => {
    const e = exposures.get(c.id)!;
    if (!e.complete) cardsComplete = false;
    if (c.d.currency === REPORT) cardKnown += e.knownPartMinor;
    return {
      cardId: c.id, snapshotId: e.statementId, exposureMinor: str(e.exposureMinor), knownPartMinor: e.knownPartMinor.toString(), complete: e.complete,
      missingComponents: e.missingComponents, pendingMinor: str(e.pendingMinor), creditLimitMinor: str(e.creditLimitMinor),
      issuerStatedOutstandingMinor: str(e.issuerStatedOutstandingMinor), issuerMinusEstimateMinor: str(e.issuerMinusEstimateMinor),
      issuerReconciliation: e.issuerReconciliation, estimatedUtilizationBps: str(e.estimatedUtilizationBps), issuerUtilizationBps: str(e.issuerUtilizationBps),
    };
  });
  warn('CARD_EXPOSURE_INCOMPLETE', 'Card exposure is incomplete; unknown components are not treated as zero', cardItems.filter((c) => !c.complete).map((c) => c.cardId));
  warn('ISSUER_ESTIMATE_DIFFERS', 'Issuer-stated outstanding differs from the estimate; reported, not adjusted', cardItems.filter((c) => c.issuerReconciliation === 'differs').map((c) => c.cardId));
  warn('CARD_NON_REPORT_CURRENCY', `Cards not in ${REPORT} were excluded from totals`, cards.filter((c) => c.d.currency !== REPORT).map((c) => c.id));

  // ---- Loans: card-linked EMIs are inside card exposure (future EMI principal); never add twice ----
  const activeLoans = loans.filter((l) => l.d.status === 'active');
  const nonCard = activeLoans.filter((l) => l.d.cardId === undefined);
  const cardLinked = activeLoans.filter((l) => l.d.cardId !== undefined);
  warn('CARD_EMI_NOT_COUNTED', 'Card-linked EMI is counted only via card exposure, which lacks future EMI principal; liabilities are understated',
    cardLinked.filter((l) => exposures.get(l.d.cardId!)?.missingComponents.includes('futureEmiPrincipal')).map((l) => l.id));
  const emiMismatch: string[] = [];
  for (const cardId of new Set(cardLinked.map((l) => l.d.cardId!))) {
    const snap = latestByCard.get(cardId);
    if (snap?.futureEmiPrincipalMinor === undefined) continue;
    const plans = cardLinked.filter((l) => l.d.cardId === cardId && l.d.currency === REPORT);
    const total = plans.reduce((a, l) => a + BigInt(l.d.remainingPrincipalMinor), 0n);
    if (total !== snap.futureEmiPrincipalMinor) emiMismatch.push(...plans.map((l) => l.id));
  }
  warn('EMI_PRINCIPAL_MISMATCH', 'Active card-linked EMI plans do not add up to the snapshot future EMI principal (missing or duplicated plan, or a stale snapshot)', emiMismatch);
  let loanTotal = 0n;
  for (const l of nonCard) if (l.d.currency === REPORT) loanTotal += BigInt(l.d.remainingPrincipalMinor);
  warn('CURRENCY_EXCLUDED', `Loans not in ${REPORT} were excluded from totals`, nonCard.filter((l) => l.d.currency !== REPORT).map((l) => l.id));

  // ---- Investments ----
  const holdingIds = new Set(holdings.map((h) => h.id));
  warn('ORPHAN_VALUATION', 'Valuations reference a missing holding and were ignored', valuations.filter((v) => !holdingIds.has(v.d.holdingId)).map((v) => v.id));
  let investTotal = 0n;
  let investComplete = true;
  const invItems = holdings.map((h) => {
    const v = latestBy(valuations.filter((x) => x.d.holdingId === h.id), (x) => x.d.asOf, (x) => x.id);
    if (!v) {
      investComplete = false;
      return { holdingId: h.id, valueMinor: null, asOf: null, valuationId: null, absoluteReturnBps: null, xirrBps: null, xirrNote: 'no valuation' };
    }
    if (h.d.currency === REPORT) investTotal += BigInt(v.d.valueMinor);
    const flows: Flow[] = (h.d.flows ?? []).map((f) => ({ date: f.date, amountMinor: BigInt(f.amountMinor) }));
    const r = holdingReturn(flows, BigInt(v.d.valueMinor), v.d.asOf.slice(0, 10), h.d.flowsComplete === true);
    // Fall back to the declared cost basis for the simple absolute return when no flows exist.
    let abs = r.absoluteReturnBps;
    if (abs === null && h.d.costMinor !== undefined && BigInt(h.d.costMinor) > 0n) {
      const cost = BigInt(h.d.costMinor);
      const gain = (BigInt(v.d.valueMinor) - cost) * 10_000n;
      abs = gain >= 0n ? (gain + cost / 2n) / cost : -((-gain + cost / 2n) / cost);
    }
    return {
      holdingId: h.id, valueMinor: v.d.valueMinor, asOf: v.d.asOf, valuationId: v.id, absoluteReturnBps: str(abs), xirrBps: str(r.xirrBps),
      xirrNote: r.xirrBps === null ? 'not computed: flows incomplete or insufficient' : 'computed from complete dated flows',
    };
  });
  warn('HOLDING_WITHOUT_VALUATION', 'Some holdings have no valuation snapshot', invItems.filter((i) => i.valueMinor === null).map((i) => i.holdingId));

  const assets = cashTotal + investTotal;
  const liabilities = cardKnown + loanTotal;
  const complete = warnings.length === 0 && cashComplete && cardsComplete && investComplete;

  return {
    schemaVersion: 1,
    generatedAt: now.toISOString(),
    reportingCurrency: REPORT,
    coverage: { complete, warnings },
    cash: { totalMinor: cashTotal.toString(), complete: cashComplete, accounts: cashItems, sources: cashSources },
    cards: {
      knownExposureMinor: cardKnown.toString(), complete: cardsComplete, items: cardItems,
      limitGroups: groups.map((g) => ({ groupId: g.groupId, cardIds: g.cardIds, creditLimitMinor: str(g.creditLimitMinor), exposureMinor: str(g.exposureMinor), complete: g.complete, mixedCurrency: g.mixedCurrency, estimatedUtilizationBps: str(g.estimatedUtilizationBps) })),
    },
    loans: { nonCardOutstandingMinor: loanTotal.toString(), cardLinkedCount: cardLinked.length, nonCardCount: nonCard.length },
    investments: { totalValueMinor: investTotal.toString(), complete: investComplete, items: invItems },
    netWorth: {
      assetsMinor: assets.toString(), liabilitiesMinor: liabilities.toString(), netWorthMinor: (assets - liabilities).toString(),
      /** True only when every input is present; otherwise a known-items figure, not a true total. */
      isTrueTotal: complete,
    },
  };
}

export function buildChargesAudit(records: readonly StoredRecord[], q: { cardId: string | null; from: string; to: string; currency: Currency }): ChargesBreakdown {
  const txns: TxnInfo[] = typed(records, 'cardTransaction').map((t) => ({
    recordId: t.id, cardId: t.d.cardId, kind: t.d.kind, amountMinor: BigInt(t.d.amountMinor), currency: t.d.currency, date: t.d.date,
    title: t.d.title, provenance: t.d.provenance, status: t.d.status, paidOn: t.d.paidOn, linkedEntryId: t.d.linkedEntryId,
  }));
  return chargesBreakdown(txns, q);
}

// ---------- Statement-based engine over stored records ----------
export function loadStatements(records: readonly StoredRecord[], cardId?: string, currency?: Currency): Stmt[] {
  return typed(records, 'statement')
    .filter((s) => (cardId === undefined || s.d.cardId === cardId) && (currency === undefined || s.d.currency === currency))
    .map((s) => ({
      id: s.id, cardId: s.d.cardId, periodStart: s.d.periodStart, periodEnd: s.d.periodEnd, dueDate: s.d.dueDate,
      openingMinor: BigInt(s.d.openingMinor), printedClosingMinor: BigInt(s.d.printedClosingMinor), sourceId: s.d.sourceId, provenance: s.d.provenance,
      lines: s.d.lines.map((l) => ({ ...l, amountMinor: BigInt(l.amountMinor), sourceRef: l.sourceRef })),
    }));
}

const mstr = (v: bigint) => v.toString();

export function buildReconciliation(records: readonly StoredRecord[], q: { cardId?: string | undefined } & Period) {
  const all = loadStatements(records, q.cardId);
  const results = reconcile(all).filter((r) => {
    const s = all.find((x) => x.id === r.statementId)!;
    return (q.from === undefined || s.periodEnd >= q.from) && (q.to === undefined || s.periodEnd <= q.to);
  });
  const nz = (v: bigint | null) => (v === null ? null : mstr(v));
  return {
    schemaVersion: 1,
    results: results.map((r) => ({
      statementId: r.statementId, cardId: r.cardId, status: r.status,
      computedClosingMinor: mstr(r.computedClosingMinor), printedClosingMinor: mstr(r.printedClosingMinor), differenceMinor: mstr(r.differenceMinor),
      openingDifferenceMinor: nz(r.openingDifferenceMinor), missingMonthsBefore: r.missingMonthsBefore, gapDifferenceMinor: nz(r.gapDifferenceMinor),
      estimatedLineCount: r.estimatedLineCount, issues: r.issues,
      totals: {
        purchasesMinor: mstr(r.totals.purchases), paymentsMinor: mstr(r.totals.payments), refundsMinor: mstr(r.totals.refunds), interestMinor: mstr(r.totals.interest),
        feesMinor: mstr(r.totals.fees), taxesMinor: mstr(r.totals.taxes), reversalsMinor: mstr(r.totals.reversals), emiConversionsMinor: mstr(r.totals.emiConversions),
        emiInstalmentsMinor: mstr(r.totals.emiInstalments), adjustmentsDebitMinor: mstr(r.totals.adjustmentsDebit), adjustmentsCreditMinor: mstr(r.totals.adjustmentsCredit),
      },
    })),
  };
}

export function buildCostOfCredit(records: readonly StoredRecord[], q: { cardId?: string | undefined; grouping: Grouping } & Period) {
  // Aggregates are INR-only: a foreign-currency statement is never summed into INR totals (no FX rate).
  const statements = loadStatements(records, undefined, REPORT);
  const cards = typed(records, 'creditCard').filter((c) => c.d.currency === REPORT);
  const snaps = typed(records, 'cardSnapshot');
  const cardEmi: CardEmi[] = cards.map((c) => {
    const latest = latestSnapshot(snaps.filter((s) => s.d.cardId === c.id).map((s) => ({ recordId: s.id, cardId: s.d.cardId, currency: s.d.currency, asOf: s.d.asOf, futureEmiPrincipalMinor: big(s.d.futureEmiPrincipalMinor) })));
    return { cardId: c.id, futureEmiPrincipalMinor: latest?.futureEmiPrincipalMinor ?? null };
  });
  const c = costOfCredit({ statements, cards: cardEmi, period: { from: q.from, to: q.to }, cardId: q.cardId, grouping: q.grouping });
  const ch = (x: { interestMinor: bigint; feesMinor: bigint; taxesMinor: bigint; reversalsMinor: bigint; netMinor: bigint }) => ({
    interestMinor: mstr(x.interestMinor), feesMinor: mstr(x.feesMinor), taxesMinor: mstr(x.taxesMinor), reversalsMinor: mstr(x.reversalsMinor), netMinor: mstr(x.netMinor),
  });
  const currencies = new Set(typed(records, 'statement').map((s) => s.d.currency));
  return {
    schemaVersion: 1,
    /** Only INR statements are aggregated; other currencies are never summed with INR. */
    currency: REPORT,
    excludedCurrencies: [...currencies].filter((x) => x !== REPORT),
    charges: ch(c.charges),
    confirmedPaymentsMinor: mstr(c.confirmedPaymentsMinor),
    outstandingMinor: mstr(c.outstandingMinor),
    futureEmiPrincipalMinor: mstr(c.futureEmiPrincipalMinor),
    futureEmiPrincipalComplete: c.futureEmiPrincipalCompleteness.unknownCards === 0,
    futureEmiPrincipalCompleteness: c.futureEmiPrincipalCompleteness,
    purchasesMinor: mstr(c.purchasesMinor),
    byCard: c.byCard.map((x) => ({ cardId: x.cardId, ...ch(x) })),
    byCategory: c.byCategory.map((x) => ({ category: x.category, amountMinor: mstr(x.amountMinor), count: x.count })),
    byBucket: c.byBucket.map((x) => ({ start: x.start, ...ch(x) })),
    duplicatesExcluded: c.duplicatesExcluded,
    statementCount: c.statementCount,
    needsReviewCount: c.needsReviewCount,
    missingStatementCount: c.missingStatementCount,
    estimatedLineCount: c.estimatedLineCount,
  };
}
