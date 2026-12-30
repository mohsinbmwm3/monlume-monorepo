/**
 * Statement reconciliation, de-duplication and Cost of Credit. A TypeScript port of the iOS engine
 * (MonLume/Domain/Cards/Reconciliation.swift) specified in the iOS docs/API_CONTRACT.md section 5.
 * Equivalence is checked by tests against the iOS golden fixtures. Pure, exact (bigint), deterministic.
 *
 * Calendar rule: business dates are Asia/Kolkata calendar dates carried as ISO strings, so period
 * boundaries never shift with the server time zone and string comparison is chronological.
 */
import type { StatementCategory } from '../sync/schemas.js';

export type Direction = 'debit' | 'credit';
export type ChargeGroup = 'interest' | 'fees' | 'taxes' | 'reversals';

export interface StmtLine {
  id: string;
  statementId: string;
  cardId: string;
  date: string;
  title: string;
  amountMinor: bigint;
  direction: Direction;
  category: StatementCategory;
  provenance: string;
  sourceRef: string;
  linkedLineId?: string | undefined;
}

export interface Stmt {
  id: string;
  cardId: string;
  periodStart: string;
  periodEnd: string;
  dueDate?: string | undefined;
  openingMinor: bigint;
  printedClosingMinor: bigint;
  sourceId: string;
  provenance: string;
  lines: StmtLine[];
}

export function chargeGroup(c: StatementCategory): ChargeGroup | null {
  switch (c) {
    case 'financeInterest': return 'interest';
    case 'lateFee': case 'emiProcessingFee': case 'annualFee': case 'forexMarkup': case 'otherFee': return 'fees';
    case 'gst': return 'taxes';
    case 'reversal': return 'reversals';
    default: return null;
  }
}
const isCharge = (c: StatementCategory) => chargeGroup(c) !== null;

const monthIndex = (iso: string) => Number(iso.slice(0, 4)) * 12 + Number(iso.slice(5, 7));
const cmp = (a: string, b: string) => (a < b ? -1 : a > b ? 1 : 0);

// ---- Totals ----
export interface StatementTotals {
  opening: bigint;
  purchases: bigint; payments: bigint; refunds: bigint; interest: bigint; fees: bigint; taxes: bigint; reversals: bigint;
  emiConversions: bigint; emiInstalments: bigint; adjustmentsDebit: bigint; adjustmentsCredit: bigint;
  totalDebits: bigint; totalCredits: bigint;
  computedClosing: bigint;
  netCharges: bigint;
}

export function totals(s: Stmt): StatementTotals {
  const t = { opening: s.openingMinor, purchases: 0n, payments: 0n, refunds: 0n, interest: 0n, fees: 0n, taxes: 0n, reversals: 0n, emiConversions: 0n, emiInstalments: 0n, adjustmentsDebit: 0n, adjustmentsCredit: 0n, totalDebits: 0n, totalCredits: 0n };
  for (const l of s.lines) {
    const a = l.amountMinor;
    switch (l.category) {
      case 'purchase': t.purchases += a; break;
      case 'payment': t.payments += a; break;
      case 'refund': t.refunds += a; break;
      case 'financeInterest': t.interest += a; break;
      case 'lateFee': case 'emiProcessingFee': case 'annualFee': case 'forexMarkup': case 'otherFee': t.fees += a; break;
      case 'gst': t.taxes += a; break;
      case 'reversal': t.reversals += a; break;
      case 'emiConversion': t.emiConversions += a; break;
      case 'emiInstalment': t.emiInstalments += a; break;
      case 'adjustment': if (l.direction === 'debit') t.adjustmentsDebit += a; else t.adjustmentsCredit += a; break;
    }
    if (l.direction === 'debit') t.totalDebits += a; else t.totalCredits += a;
  }
  return { ...t, computedClosing: t.opening + t.totalDebits - t.totalCredits, netCharges: t.interest + t.fees + t.taxes - t.reversals };
}

// ---- Reconciliation ----
export type ReconStatus = 'reconciled' | 'mismatch' | 'missingStatement' | 'continuityBreak' | 'estimated';
export interface ReconResult {
  statementId: string;
  cardId: string;
  status: ReconStatus;
  computedClosingMinor: bigint;
  printedClosingMinor: bigint;
  differenceMinor: bigint;
  openingDifferenceMinor: bigint | null;
  missingMonthsBefore: number;
  gapDifferenceMinor: bigint | null;
  estimatedLineCount: number;
  totals: StatementTotals;
  /** Machine-readable issue codes (the iOS app renders localised text). */
  issues: string[];
}

export function reconcile(statements: readonly Stmt[]): ReconResult[] {
  const byCard = new Map<string, Stmt[]>();
  for (const s of statements) byCard.set(s.cardId, [...(byCard.get(s.cardId) ?? []), s]);
  const results: ReconResult[] = [];
  for (const group of byCard.values()) {
    const sorted = [...group].sort((a, b) => cmp(a.periodEnd, b.periodEnd) || cmp(a.id, b.id));
    let prev: Stmt | undefined;
    for (const s of sorted) {
      const t = totals(s);
      const diff = s.printedClosingMinor - t.computedClosing;
      let missing = 0;
      let openingDiff: bigint | null = null;
      let gapDiff: bigint | null = null;
      if (prev) {
        missing = Math.max(monthIndex(s.periodEnd) - monthIndex(prev.periodEnd) - 1, 0);
        const od = s.openingMinor - prev.printedClosingMinor;
        if (missing === 0) openingDiff = od; else gapDiff = od;
      }
      const est = s.lines.filter((l) => l.provenance === 'estimated' || l.provenance === 'unknown').length;
      const issues: string[] = [];
      if (diff !== 0n) issues.push('CLOSING_DIFFERENCE');
      if (missing > 0) issues.push('MISSING_STATEMENT');
      if (openingDiff !== null && openingDiff !== 0n) issues.push('OPENING_DIFFERENCE');
      if (est > 0) issues.push('ESTIMATED_LINES');
      const status: ReconStatus =
        diff !== 0n ? 'mismatch' : missing > 0 ? 'missingStatement' : (openingDiff ?? 0n) !== 0n ? 'continuityBreak' : est > 0 ? 'estimated' : 'reconciled';
      results.push({ statementId: s.id, cardId: s.cardId, status, computedClosingMinor: t.computedClosing, printedClosingMinor: s.printedClosingMinor, differenceMinor: diff, openingDifferenceMinor: openingDiff, missingMonthsBefore: missing, gapDifferenceMinor: gapDiff, estimatedLineCount: est, totals: t, issues });
      prev = s;
    }
  }
  return results.sort((a, b) => cmp(a.cardId, b.cardId) || cmp(a.statementId, b.statementId));
}

// ---- De-duplication ----
export const dedupeKey = (l: StmtLine): string =>
  `${l.cardId}|${l.date}|${l.amountMinor}|${l.category}|${l.title.toLowerCase().split(/\s+/).filter(Boolean).join(' ')}`;

export function deduplicate(statements: readonly Stmt[]): { kept: { line: StmtLine; statementDate: string }[]; duplicates: StmtLine[] } {
  const seen = new Map<string, string>();
  const kept: { line: StmtLine; statementDate: string }[] = [];
  const duplicates: StmtLine[] = [];
  for (const s of [...statements].sort((a, b) => cmp(a.periodEnd, b.periodEnd) || cmp(a.id, b.id))) {
    for (const l of s.lines) {
      const key = dedupeKey(l);
      const first = seen.get(key);
      if (first !== undefined && first !== s.id) duplicates.push(l);
      else {
        seen.set(key, s.id);
        kept.push({ line: l, statementDate: s.periodEnd });
      }
    }
  }
  return { kept, duplicates };
}

// ---- Periods ----
export interface Period {
  /** Inclusive ISO date; undefined = unbounded. */
  from?: string | undefined;
  to?: string | undefined;
}
/** Inclusive calendar-day bounds (the iOS contract treats custom `to` as to + 1 day, exclusive). A reversed range is tolerated by swapping. */
export function inPeriod(date: string, p: Period): boolean {
  let { from, to } = p;
  if (from !== undefined && to !== undefined && from > to) [from, to] = [to, from];
  return (from === undefined || date >= from) && (to === undefined || date <= to);
}

export type Grouping = 'month' | 'quarter' | 'year';
export function bucketStart(date: string, g: Grouping): string {
  const y = date.slice(0, 4);
  const m = Number(date.slice(5, 7));
  if (g === 'year') return `${y}-01-01`;
  if (g === 'quarter') return `${y}-${String(Math.floor((m - 1) / 3) * 3 + 1).padStart(2, '0')}-01`;
  return `${y}-${String(m).padStart(2, '0')}-01`;
}

// ---- Cost of credit ----
export interface Charges { interestMinor: bigint; feesMinor: bigint; taxesMinor: bigint; reversalsMinor: bigint; netMinor: bigint }
const mkCharges = (i: bigint, f: bigint, t: bigint, r: bigint): Charges => ({ interestMinor: i, feesMinor: f, taxesMinor: t, reversalsMinor: r, netMinor: i + f + t - r });

export interface CostOfCredit {
  charges: Charges;
  confirmedPaymentsMinor: bigint;
  outstandingMinor: bigint;
  /** Sum over cards whose future EMI principal is known. */
  futureEmiPrincipalMinor: bigint;
  futureEmiPrincipalCompleteness: { knownCards: number; unknownCards: number };
  purchasesMinor: bigint;
  byCard: ({ cardId: string } & Charges)[];
  byCategory: { category: StatementCategory; amountMinor: bigint; count: number }[];
  byBucket: ({ start: string } & Charges)[];
  duplicatesExcluded: number;
  statementCount: number;
  needsReviewCount: number;
  missingStatementCount: number;
  estimatedLineCount: number;
}

export interface CardEmi { cardId: string; futureEmiPrincipalMinor: bigint | null }

/**
 * Charges are attributed to the statement that billed them (its periodEnd), not the transaction date.
 * "Billed" is never "paid". Payments are never allocated to principal, interest or fees.
 */
export function costOfCredit(opts: { statements: readonly Stmt[]; cards: readonly CardEmi[]; period: Period; cardId?: string | undefined; grouping?: Grouping }): CostOfCredit {
  const grouping = opts.grouping ?? 'month';
  const scoped = opts.statements.filter((s) => opts.cardId === undefined || s.cardId === opts.cardId);
  const dedupe = deduplicate(scoped);
  const inP = dedupe.kept.filter((k) => inPeriod(k.statementDate, opts.period));
  const sum = (pred: (l: StmtLine) => boolean) => inP.filter((k) => pred(k.line)).reduce((a, k) => a + k.line.amountMinor, 0n);
  const grp = (items: typeof inP, g: ChargeGroup) => items.filter((k) => chargeGroup(k.line.category) === g).reduce((a, k) => a + k.line.amountMinor, 0n);
  const chargeItems = inP.filter((k) => isCharge(k.line.category));

  const charges = mkCharges(sum((l) => chargeGroup(l.category) === 'interest'), sum((l) => chargeGroup(l.category) === 'fees'), sum((l) => chargeGroup(l.category) === 'taxes'), sum((l) => chargeGroup(l.category) === 'reversals'));

  const cardIds = [...new Set(chargeItems.map((k) => k.line.cardId))];
  const byCard = cardIds.map((cardId) => {
    const items = chargeItems.filter((k) => k.line.cardId === cardId);
    return { cardId, ...mkCharges(grp(items, 'interest'), grp(items, 'fees'), grp(items, 'taxes'), grp(items, 'reversals')) };
  }).sort((a, b) => (a.netMinor === b.netMinor ? cmp(a.cardId, b.cardId) : a.netMinor > b.netMinor ? -1 : 1));

  const cats = [...new Set(chargeItems.map((k) => k.line.category))];
  const byCategory = cats.map((category) => {
    const items = chargeItems.filter((k) => k.line.category === category);
    return { category, amountMinor: items.reduce((a, k) => a + k.line.amountMinor, 0n), count: items.length };
  }).sort((a, b) => (a.amountMinor === b.amountMinor ? cmp(a.category, b.category) : a.amountMinor > b.amountMinor ? -1 : 1));

  const starts = [...new Set(chargeItems.map((k) => bucketStart(k.statementDate, grouping)))].sort();
  const byBucket = starts.map((start) => {
    const items = chargeItems.filter((k) => bucketStart(k.statementDate, grouping) === start);
    return { start, ...mkCharges(grp(items, 'interest'), grp(items, 'fees'), grp(items, 'taxes'), grp(items, 'reversals')) };
  });

  const inScope = scoped.filter((s) => inPeriod(s.periodEnd, opts.period));
  const inScopeIds = new Set(inScope.map((s) => s.id));
  const results = reconcile(inScope.length === 0 ? [] : scoped).filter((r) => inScopeIds.has(r.statementId));

  const latestByCard = new Map<string, Stmt>();
  for (const s of scoped) {
    const cur = latestByCard.get(s.cardId);
    if (!cur || cmp(s.periodEnd, cur.periodEnd) > 0) latestByCard.set(s.cardId, s);
  }
  const outstanding = [...latestByCard.values()].reduce((a, s) => a + s.printedClosingMinor, 0n);

  const cardsInScope = opts.cards.filter((c) => opts.cardId === undefined || c.cardId === opts.cardId);
  const known = cardsInScope.filter((c) => c.futureEmiPrincipalMinor !== null);

  return {
    charges,
    confirmedPaymentsMinor: sum((l) => l.category === 'payment'),
    outstandingMinor: outstanding,
    futureEmiPrincipalMinor: known.reduce((a, c) => a + (c.futureEmiPrincipalMinor ?? 0n), 0n),
    futureEmiPrincipalCompleteness: { knownCards: known.length, unknownCards: cardsInScope.length - known.length },
    purchasesMinor: sum((l) => l.category === 'purchase'),
    byCard, byCategory, byBucket,
    duplicatesExcluded: dedupe.duplicates.length,
    statementCount: inScope.length,
    needsReviewCount: results.filter((r) => r.status !== 'reconciled').length,
    missingStatementCount: results.reduce((a, r) => a + r.missingMonthsBefore, 0),
    estimatedLineCount: results.reduce((a, r) => a + r.estimatedLineCount, 0),
  };
}
