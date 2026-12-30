import { type Currency, ratioBps } from './money.js';

export interface CardInfo {
  recordId: string;
  currency: Currency;
  limitGroupId?: string | undefined;
}

export interface SnapshotInfo {
  recordId: string;
  cardId: string;
  currency: Currency;
  asOf: string;
  statementDate?: string | undefined;
  creditLimitMinor?: bigint | undefined;
  remainingBilledMinor?: bigint | undefined;
  postedUnbilledMinor?: bigint | undefined;
  futureEmiPrincipalMinor?: bigint | undefined;
  pendingMinor?: bigint | undefined;
  issuerStatedOutstandingMinor?: bigint | undefined;
}

export type ExposureComponent = 'remainingBilled' | 'postedUnbilled' | 'futureEmiPrincipal';

export interface CardExposure {
  cardId: string;
  statementId: string | null;
  /** Null when no statement exists or any required component is unknown (never silently zero). */
  exposureMinor: bigint | null;
  /** Sum of the components that are known. */
  knownPartMinor: bigint;
  complete: boolean;
  missingComponents: ExposureComponent[];
  /** Pending is reported separately and is never part of exposure. */
  pendingMinor: bigint | null;
  creditLimitMinor: bigint | null;
  issuerStatedOutstandingMinor: bigint | null;
  /**
   * Issuer-stated outstanding minus our estimate (null unless both exist). Reported, never "fixed":
   * issuers may include or exclude pending items and EMI principal differently.
   */
  issuerMinusEstimateMinor: bigint | null;
  issuerReconciliation: 'matches' | 'differs' | 'unavailable';
  /** Estimated utilization from our own calculation. */
  estimatedUtilizationBps: bigint | null;
  /** Issuer-stated utilization, reported separately because semantics may differ. */
  issuerUtilizationBps: bigint | null;
}

/** Deterministic "latest": newest asOf, then recordId. */
export function latestSnapshot(statements: readonly SnapshotInfo[]): SnapshotInfo | null {
  let best: SnapshotInfo | null = null;
  for (const s of statements) {
    if (best === null || s.asOf > best.asOf || (s.asOf === best.asOf && s.recordId > best.recordId)) {
      best = s;
    }
  }
  return best;
}

/**
 * Card exposure = remaining billed + posted unbilled + future unbilled EMI principal.
 * Categories are assumed non-overlapping as defined by the statement snapshot contract;
 * pending amounts are excluded.
 */
export function cardExposure(cardId: string, statement: SnapshotInfo | null): CardExposure {
  if (statement === null) {
    return {
      cardId,
      statementId: null,
      exposureMinor: null,
      knownPartMinor: 0n,
      complete: false,
      missingComponents: ['remainingBilled', 'postedUnbilled', 'futureEmiPrincipal'],
      pendingMinor: null,
      creditLimitMinor: null,
      issuerStatedOutstandingMinor: null,
      issuerMinusEstimateMinor: null,
      issuerReconciliation: 'unavailable',
      estimatedUtilizationBps: null,
      issuerUtilizationBps: null,
    };
  }
  const parts: [ExposureComponent, bigint | undefined][] = [
    ['remainingBilled', statement.remainingBilledMinor],
    ['postedUnbilled', statement.postedUnbilledMinor],
    ['futureEmiPrincipal', statement.futureEmiPrincipalMinor],
  ];
  const missing = parts.filter(([, v]) => v === undefined).map(([k]) => k);
  const known = parts.reduce((acc, [, v]) => acc + (v ?? 0n), 0n);
  const complete = missing.length === 0;
  const exposure = complete ? known : null;
  const issuer = statement.issuerStatedOutstandingMinor ?? null;
  const limit = statement.creditLimitMinor;
  return {
    cardId,
    statementId: statement.recordId,
    exposureMinor: exposure,
    knownPartMinor: known,
    complete,
    missingComponents: missing,
    pendingMinor: statement.pendingMinor ?? null,
    creditLimitMinor: limit ?? null,
    issuerStatedOutstandingMinor: issuer,
    issuerMinusEstimateMinor: exposure !== null && issuer !== null ? issuer - exposure : null,
    issuerReconciliation: exposure === null || issuer === null ? 'unavailable' : issuer === exposure ? 'matches' : 'differs',
    estimatedUtilizationBps: exposure === null || limit === undefined ? null : ratioBps(exposure, limit),
    issuerUtilizationBps: issuer === null || limit === undefined ? null : ratioBps(issuer, limit),
  };
}

export interface LimitGroupSummary {
  groupId: string;
  cardIds: string[];
  /** Shared limit counted once (limit from the most recent member statement). */
  creditLimitMinor: bigint | null;
  exposureMinor: bigint | null;
  complete: boolean;
  /** Members in different currencies cannot share one limit or be summed; such a group is never totalled. */
  mixedCurrency: boolean;
  estimatedUtilizationBps: bigint | null;
}

/** Groups cards sharing a limit so the limit is counted once and exposures are summed. */
export function summarizeLimitGroups(
  cards: readonly CardInfo[],
  exposures: ReadonlyMap<string, CardExposure>,
  statements: ReadonlyMap<string, SnapshotInfo | null>,
): LimitGroupSummary[] {
  const groups = new Map<string, CardInfo[]>();
  for (const c of cards) {
    if (c.limitGroupId === undefined) continue;
    const list = groups.get(c.limitGroupId) ?? [];
    list.push(c);
    groups.set(c.limitGroupId, list);
  }
  const out: LimitGroupSummary[] = [];
  for (const [groupId, members] of [...groups].sort(([a], [b]) => (a < b ? -1 : 1))) {
    const latest = latestSnapshot(
      members.map((m) => statements.get(m.recordId)).filter((s): s is SnapshotInfo => !!s),
    );
    const mixedCurrency = new Set(members.map((m) => m.currency)).size > 1;
    let complete = latest !== null && !mixedCurrency;
    let total = 0n;
    for (const m of members) {
      const e = exposures.get(m.recordId);
      if (!e || e.exposureMinor === null) complete = false;
      else total += e.exposureMinor;
    }
    const limit = latest?.creditLimitMinor ?? null;
    out.push({
      groupId,
      cardIds: members.map((m) => m.recordId).sort(),
      creditLimitMinor: limit,
      exposureMinor: complete ? total : null,
      complete,
      mixedCurrency,
      estimatedUtilizationBps: complete && limit !== null ? ratioBps(total, limit) : null,
    });
  }
  return out;
}
