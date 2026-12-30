import type { StoredRecord } from '../repositories/types.js';
import { RECORD_SCHEMAS, type RecordKind } from '../sync/schemas.js';
import { cardExposure, latestStatement, summarizeLimitGroups, type CardInfo, type StatementInfo } from './cards.js';
import { chargesBreakdown, type ChargesBreakdown, type TxnInfo } from './charges.js';
import { holdingReturn, type Flow } from './wealth.js';
import type { Currency } from './money.js';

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

export function buildOverview(records: readonly StoredRecord[], now: Date) {
  const warnings: Warning[] = [];
  const warn = (code: string, message: string, recordIds: string[]) => recordIds.length > 0 && warnings.push({ code, message, recordIds });
  const REPORT: Currency = 'INR';

  const accounts = typed(records, 'bankAccount');
  const snapshots = typed(records, 'balanceSnapshot');
  const cards = typed(records, 'creditCard');
  const statements = typed(records, 'cardStatement');
  const loans = typed(records, 'loan');
  const holdings = typed(records, 'investmentHolding');
  const valuations = typed(records, 'valuationSnapshot');

  // ---- Cash ----
  const accountIds = new Set(accounts.map((a) => a.id));
  const orphanSnapshots = snapshots.filter((s) => !accountIds.has(s.d.accountId)).map((s) => s.id);
  warn('ORPHAN_BALANCE_SNAPSHOT', 'Balance snapshots reference a missing account and were ignored', orphanSnapshots);
  const cashItems = [];
  const cashSources: string[] = [];
  let cashTotal = 0n;
  let cashComplete = true;
  const excluded: string[] = [];
  for (const a of accounts) {
    const own = snapshots.filter((s) => s.d.accountId === a.id);
    const ledger = latestBy(own.filter((s) => s.d.balanceType === 'ledger'), (s) => s.d.asOf, (s) => s.id);
    const chosen = ledger ?? latestBy(own, (s) => s.d.asOf, (s) => s.id);
    if (!chosen) {
      cashComplete = false;
      cashItems.push({ accountId: a.id, balanceMinor: null, balanceType: null, asOf: null, source: null, snapshotId: null });
      continue;
    }
    if (!ledger) warn('BALANCE_AVAILABLE_ONLY', 'Only an available balance exists; it is not a ledger balance', [a.id]);
    cashItems.push({ accountId: a.id, balanceMinor: chosen.d.balanceMinor, balanceType: chosen.d.balanceType, asOf: chosen.d.asOf, source: chosen.d.source, snapshotId: chosen.id });
    cashSources.push(chosen.id);
    if (chosen.d.currency !== REPORT) {
      excluded.push(a.id);
      continue;
    }
    cashTotal += BigInt(chosen.d.balanceMinor);
  }
  warn('CURRENCY_EXCLUDED', `Items not in ${REPORT} were excluded from totals (no FX rate supplied)`, excluded);
  if (accounts.length > 0 && cashItems.some((i) => i.balanceMinor === null)) {
    warn('ACCOUNT_WITHOUT_BALANCE', 'Some accounts have no balance snapshot', accounts.filter((a) => !snapshots.some((s) => s.d.accountId === a.id)).map((a) => a.id));
  }

  // ---- Cards ----
  const cardInfos: CardInfo[] = cards.map((c) => ({ recordId: c.id, currency: c.d.currency, limitGroupId: c.d.limitGroupId }));
  const cardIds = new Set(cards.map((c) => c.id));
  const orphanStatements = statements.filter((s) => !cardIds.has(s.d.cardId)).map((s) => s.id);
  warn('ORPHAN_STATEMENT', 'Statements reference a missing card and were ignored', orphanStatements);
  const stmtInfo = (s: Typed<'cardStatement'>): StatementInfo => ({
    recordId: s.id, cardId: s.d.cardId, currency: s.d.currency, asOf: s.d.asOf, statementDate: s.d.statementDate,
    creditLimitMinor: BigInt(s.d.creditLimitMinor),
    remainingBilledMinor: big(s.d.remainingBilledMinor), postedUnbilledMinor: big(s.d.postedUnbilledMinor),
    futureEmiPrincipalMinor: big(s.d.futureEmiPrincipalMinor), pendingMinor: big(s.d.pendingMinor),
    issuerStatedOutstandingMinor: big(s.d.issuerStatedOutstandingMinor),
  });
  const latestByCard = new Map<string, StatementInfo | null>();
  const exposures = new Map<string, ReturnType<typeof cardExposure>>();
  for (const c of cards) {
    const l = latestStatement(statements.filter((s) => s.d.cardId === c.id).map(stmtInfo));
    latestByCard.set(c.id, l);
    exposures.set(c.id, cardExposure(c.id, l));
  }
  const groups = summarizeLimitGroups(cardInfos, exposures, latestByCard);
  let cardKnown = 0n;
  let cardsComplete = true;
  const cardItems = cards.map((c) => {
    const e = exposures.get(c.id)!;
    if (!e.complete) cardsComplete = false;
    if (c.d.currency === REPORT) cardKnown += e.knownPartMinor;
    return {
      cardId: c.id,
      statementId: e.statementId,
      exposureMinor: str(e.exposureMinor),
      knownPartMinor: e.knownPartMinor.toString(),
      complete: e.complete,
      missingComponents: e.missingComponents,
      pendingMinor: str(e.pendingMinor),
      creditLimitMinor: str(e.creditLimitMinor),
      issuerStatedOutstandingMinor: str(e.issuerStatedOutstandingMinor),
      estimatedUtilizationBps: str(e.estimatedUtilizationBps),
      issuerUtilizationBps: str(e.issuerUtilizationBps),
    };
  });
  warn('CARD_EXPOSURE_INCOMPLETE', 'Card exposure is incomplete; unknown components are not treated as zero', cardItems.filter((c) => !c.complete).map((c) => c.cardId));
  warn('CARD_NON_REPORT_CURRENCY', `Cards not in ${REPORT} were excluded from totals`, cards.filter((c) => c.d.currency !== REPORT).map((c) => c.id));

  // ---- Loans: card-linked EMIs are inside card exposure (futureEmiPrincipal); never add twice ----
  const activeLoans = loans.filter((l) => l.d.status === 'active');
  const nonCard = activeLoans.filter((l) => l.d.cardId === undefined);
  const cardLinked = activeLoans.filter((l) => l.d.cardId !== undefined);
  const missingEmi = cardLinked.filter((l) => exposures.get(l.d.cardId!)?.missingComponents.includes('futureEmiPrincipal')).map((l) => l.id);
  warn('CARD_EMI_NOT_COUNTED', 'Card-linked EMI is counted only via card exposure, which lacks future EMI principal; liabilities are understated', missingEmi);
  let loanTotal = 0n;
  const nonReportLoans = nonCard.filter((l) => l.d.currency !== REPORT).map((l) => l.id);
  for (const l of nonCard) if (l.d.currency === REPORT) loanTotal += BigInt(l.d.outstandingPrincipalMinor);
  warn('CURRENCY_EXCLUDED', `Loans not in ${REPORT} were excluded from totals`, nonReportLoans);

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
    return {
      holdingId: h.id, valueMinor: v.d.valueMinor, asOf: v.d.asOf, valuationId: v.id,
      absoluteReturnBps: str(r.absoluteReturnBps), xirrBps: str(r.xirrBps),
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
    cards: { knownExposureMinor: cardKnown.toString(), complete: cardsComplete, items: cardItems, limitGroups: groups.map((g) => ({ groupId: g.groupId, cardIds: g.cardIds, creditLimitMinor: str(g.creditLimitMinor), exposureMinor: str(g.exposureMinor), complete: g.complete, estimatedUtilizationBps: str(g.estimatedUtilizationBps) })) },
    loans: { nonCardOutstandingMinor: loanTotal.toString(), cardLinkedCount: cardLinked.length, nonCardCount: nonCard.length },
    investments: { totalValueMinor: investTotal.toString(), complete: investComplete, items: invItems },
    netWorth: {
      assetsMinor: assets.toString(),
      liabilitiesMinor: liabilities.toString(),
      netWorthMinor: (assets - liabilities).toString(),
      /** True only when every input is present; otherwise this is a known-items figure, not a true total. */
      isTrueTotal: complete,
    },
  };
}

export function buildChargesAudit(
  records: readonly StoredRecord[],
  q: { cardId: string | null; from: string; to: string; currency: Currency },
): ChargesBreakdown {
  const txns: TxnInfo[] = typed(records, 'cardTransaction').map((t) => ({
    recordId: t.id, cardId: t.d.cardId, kind: t.d.kind, amountMinor: BigInt(t.d.amountMinor), currency: t.d.currency,
    date: t.d.date, status: t.d.status, paidOn: t.d.paidOn, linkedRecordId: t.d.linkedRecordId, verified: t.d.verified,
  }));
  return chargesBreakdown(txns, q);
}
