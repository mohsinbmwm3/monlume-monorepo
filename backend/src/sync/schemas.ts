import { z } from 'zod';
import { MINOR_MAX, MINOR_PATTERN, SUPPORTED_CURRENCIES } from '../domain/money.js';

/** Current wire/schema version. See docs/SYNC.md for the migration policy. */
export const SCHEMA_VERSION = 1;
export const SUPPORTED_SCHEMA_VERSIONS = [1] as const;
/** Version of the cloud-sync consent text the client must have shown before enabling sync. */
export const CONSENT_VERSION = 1;

/** Opaque, client-chosen id (iOS uses strings such as "stmt-aurora-202610"; UUIDs also fit). No '#', no whitespace. */
export const OPAQUE_ID_PATTERN = /^[A-Za-z0-9][A-Za-z0-9._:-]{0,63}$/;
const id = z.string().regex(OPAQUE_ID_PATTERN);
const mutationId = z.uuid();
const currency = z.enum(SUPPORTED_CURRENCIES);
const currencyDefaultInr = currency.default('INR');
const isoDate = z.iso.date();
const timestamp = z.iso.datetime(); // UTC ("Z") only
const text = (max: number) => z.string().trim().min(1).max(max);
const last4 = z.string().regex(/^[0-9]{4}$/); // never full numbers

/** Never throws: refinements may run even when the pattern check already failed. */
const big = (s: string): bigint | null => (MINOR_PATTERN.test(s) ? BigInt(s) : null);
const minorBase = z.string().regex(MINOR_PATTERN).refine((s) => {
  const n = big(s);
  return n !== null && n <= MINOR_MAX && n >= -MINOR_MAX;
});
/** Signed amount (e.g. overdrawn balance, statement balances, cash flows). */
export const minorSigned = minorBase;
export const minorNonNeg = minorBase.refine((s) => (big(s) ?? -1n) >= 0n, 'must be >= 0');
export const minorPositive = minorBase.refine((s) => (big(s) ?? 0n) > 0n, 'must be > 0');

/** Same values as the iOS `Provenance` enum. `demo` is accepted by the schema but rejected on push outside local stage. */
export const PROVENANCE = ['demo', 'verified', 'manual', 'estimated', 'unknown'] as const;
const provenance = z.enum(PROVENANCE);

export const STATEMENT_CATEGORIES = [
  'purchase', 'payment', 'refund', 'financeInterest', 'lateFee', 'emiProcessingFee', 'annualFee',
  'forexMarkup', 'otherFee', 'gst', 'reversal', 'emiConversion', 'emiInstalment', 'adjustment',
] as const;
export type StatementCategory = (typeof STATEMENT_CATEGORIES)[number];

export const bankAccountData = z.strictObject({
  institutionName: text(80),
  displayName: text(80),
  lastFour: last4.optional(),
  currency: currencyDefaultInr,
  accountType: z.enum(['savings', 'current', 'wallet', 'other']).default('savings'),
});

export const balanceSnapshotData = z.strictObject({
  accountId: id,
  balanceMinor: minorSigned,
  currency: currencyDefaultInr,
  balanceType: z.enum(['ledger', 'available']),
  asOf: timestamp,
  provenance,
  sourceRef: text(200).optional(),
});

/**
 * iOS `BankTransaction`. Uploaded only when the user turns it on separately from sync itself.
 * Not insert-only: the user can change the category.
 */
export const bankTransactionData = z.strictObject({
  accountId: id,
  date: isoDate,
  title: text(120),
  amountMinor: minorPositive,
  direction: z.enum(['debit', 'credit']),
  category: text(40).default('other'),
  balanceAfterMinor: minorSigned.optional(),
  sourceId: text(64).optional(),
  currency: currencyDefaultInr,
  provenance,
});

/** iOS `CardAccount` identity part (name). The monetary position lives in `cardSnapshot`. */
export const creditCardData = z.strictObject({
  name: text(80),
  issuer: text(80).optional(),
  maskedSuffix: last4.optional(),
  currency: currencyDefaultInr,
  /** Cards sharing one credit limit use the same group id; omit for an independent limit. */
  limitGroupId: id.optional(),
});

/** iOS `CardAccount` position: limit is optional (unknown is never zero); components are optional for the same reason. */
export const cardSnapshotData = z.strictObject({
  cardId: id,
  currency: currencyDefaultInr,
  creditLimitMinor: minorNonNeg.optional(),
  remainingBilledMinor: minorNonNeg.optional(),
  postedUnbilledMinor: minorNonNeg.optional(),
  futureEmiPrincipalMinor: minorNonNeg.optional(),
  pendingMinor: minorNonNeg.optional(),
  issuerStatedOutstandingMinor: minorNonNeg.optional(),
  statementDate: isoDate.optional(),
  dueDate: isoDate.optional(),
  asOf: timestamp,
  provenance,
  sourceRef: text(200).optional(),
});

/** iOS `LedgerEntry`. Charge kinds: interest, fee, tax, reversal. */
export const ENTRY_KINDS = ['purchase', 'interest', 'fee', 'tax', 'reversal', 'payment', 'emiConversion', 'refund'] as const;
export const cardTransactionData = z
  .strictObject({
    cardId: id,
    date: isoDate,
    title: text(120),
    amountMinor: minorPositive,
    kind: z.enum(ENTRY_KINDS),
    category: text(40).default('other'),
    sourceId: text(64).optional(),
    currency: currencyDefaultInr,
    provenance,
    /** Optional billing detail not present on iOS today. */
    status: z.enum(['pending', 'posted', 'billed']).optional(),
    paidOn: isoDate.optional(),
    /** Reversal -> the fee/interest/tax entry it reverses; EMI conversion -> the purchase. */
    linkedEntryId: id.optional(),
  })
  .refine((v) => v.paidOn === undefined || v.status === 'billed', { path: ['paidOn'], message: 'paidOn requires billed' });

export const sourceDocumentData = z.strictObject({
  title: text(120),
  statementDate: isoDate,
  note: z.string().max(400).default(''),
  /** SHA-256 hex of the file the user imported (not the file itself; raw PDFs are never stored). */
  contentSha256: z.string().regex(/^[0-9a-f]{64}$/).optional(),
  pageCount: z.number().int().min(0).max(5000).optional(),
  /** How the document reached the app, and when it was imported. Never the email, its address or the file name. */
  provider: z.enum(['manual-import', 'gmail', 'account-aggregator', 'bill-fetch']).optional(),
  importedAt: timestamp.optional(),
});

const statementLine = z.strictObject({
  id,
  statementId: id,
  cardId: id,
  date: isoDate,
  title: text(120),
  amountMinor: minorPositive,
  direction: z.enum(['debit', 'credit']),
  category: z.enum(STATEMENT_CATEGORIES),
  provenance,
  sourceRef: z.string().max(200).default(''),
  linkedLineId: id.nullish().transform((v) => v ?? undefined),
});

/** iOS `Statement`: source data stored exactly as received; insert-only (edits are `correction` records). */
export const statementData = z
  .strictObject({
    cardId: id,
    currency: currencyDefaultInr,
    periodStart: isoDate,
    periodEnd: isoDate,
    dueDate: isoDate.nullish().transform((v) => v ?? undefined),
    openingMinor: minorSigned,
    printedClosingMinor: minorSigned,
    sourceId: text(64),
    provenance,
    /** As printed. Absent means not printed or not read, never zero. */
    minimumDueMinor: minorNonNeg.optional(),
    creditLimitMinor: minorNonNeg.optional(),
    /** Signed: an over-limit card has a negative available limit. */
    availableLimitMinor: minorSigned.optional(),
    lines: z.array(statementLine).max(250),
  })
  .superRefine((v, ctx) => {
    if (v.periodStart > v.periodEnd) ctx.addIssue({ code: 'custom', path: ['periodStart'], message: 'periodStart after periodEnd' });
    const ids = new Set<string>();
    v.lines.forEach((l, i) => {
      if (ids.has(l.id)) ctx.addIssue({ code: 'custom', path: ['lines', i, 'id'], message: 'duplicate line id' });
      ids.add(l.id);
      if (l.cardId !== v.cardId) ctx.addIssue({ code: 'custom', path: ['lines', i, 'cardId'], message: 'cardId mismatch' });
      if (l.date > v.periodEnd || l.date < shiftDays(v.periodStart, -31)) {
        ctx.addIssue({ code: 'custom', path: ['lines', i, 'date'], message: 'line date outside statement window' });
      }
    });
    v.lines.forEach((l, i) => {
      if (l.linkedLineId !== undefined && !ids.has(l.linkedLineId)) {
        ctx.addIssue({ code: 'custom', path: ['lines', i, 'linkedLineId'], message: 'linked line not in statement' });
      }
    });
  });

function shiftDays(iso: string, days: number): string {
  const d = new Date(`${iso}T00:00:00Z`);
  d.setUTCDate(d.getUTCDate() + days);
  return d.toISOString().slice(0, 10);
}

/** iOS `Correction`: stored beside source data, never mutates a line. Not yet applied by the engine (documented). */
export const correctionData = z.strictObject({
  statementId: id,
  lineId: id,
  field: z.enum(['category', 'linkedLineId', 'excluded']),
  value: z.string().max(80),
  reason: text(200),
  createdAt: timestamp,
  createdBy: z.enum(['user']).default('user'),
});

const installment = z.strictObject({
  dueDate: isoDate,
  principalMinor: minorNonNeg,
  interestMinor: minorNonNeg,
  status: z.enum(['scheduled', 'paid', 'overdue']),
});

/** iOS `EMIPlan` (card-linked: cardId present) plus non-card loans (cardId absent). */
export const loanData = z.strictObject({
  name: text(80),
  lenderName: text(80).optional(),
  cardId: id.optional(),
  currency: currencyDefaultInr,
  remainingPrincipalMinor: minorNonNeg,
  /** iOS stores `annualRatePercent: Double`; the wire uses integer basis points (14.5% = 1450). */
  annualRateBps: z.number().int().min(0).max(10_000).optional(),
  monthsRemaining: z.number().int().min(0).max(600).optional(),
  /** Lender's quote typed by the user; never certified by MonLume. */
  closureQuoteMinor: minorNonNeg.optional(),
  closureQuoteDate: isoDate.optional(),
  status: z.enum(['active', 'closed', 'foreclosed']).default('active'),
  installments: z.array(installment).max(120).optional(),
  asOf: timestamp.optional(),
  provenance,
});

export const investmentHoldingData = z.strictObject({
  name: text(80),
  assetClass: text(40),
  currency: currencyDefaultInr,
  costMinor: minorNonNeg.optional(),
  flows: z.array(z.strictObject({ date: isoDate, amountMinor: minorSigned })).max(200).optional(),
  flowsComplete: z.boolean().optional(),
  provenance,
});

export const valuationSnapshotData = z.strictObject({
  holdingId: id,
  valueMinor: minorNonNeg,
  currency: currencyDefaultInr,
  asOf: timestamp,
  provenance,
  sourceRef: text(200).optional(),
});

export const goalData = z.strictObject({
  title: text(80),
  currency: currencyDefaultInr,
  targetMinor: minorPositive,
  allocatedMinor: minorNonNeg.default('0'),
  targetDate: isoDate.optional(),
});

/** iOS `NetWorthSnapshot`: user-saved history. `netWorth` is derived, never stored. */
export const netWorthSnapshotData = z.strictObject({
  date: isoDate,
  currency: currencyDefaultInr,
  cashMinor: minorSigned,
  portfolioMinor: minorNonNeg,
  portfolioCostMinor: minorNonNeg,
  cardExposureMinor: minorNonNeg,
  provenance,
});

/** iOS `PlanAssumptions` (a singleton: use a fixed recordId such as "plan"). */
export const planAssumptionsData = z.strictObject({
  currency: currencyDefaultInr,
  monthlyNetSalaryMinor: minorNonNeg,
  monthlyNonCardExpensesMinor: minorNonNeg,
  cashReserveMinor: minorNonNeg,
  oneTimeBonusMinor: minorNonNeg,
  includeBonus: z.boolean(),
  months: z.number().int().min(1).max(120),
});

export const RECORD_SCHEMAS = {
  bankAccount: bankAccountData,
  balanceSnapshot: balanceSnapshotData,
  bankTransaction: bankTransactionData,
  creditCard: creditCardData,
  cardSnapshot: cardSnapshotData,
  cardTransaction: cardTransactionData,
  sourceDocument: sourceDocumentData,
  statement: statementData,
  correction: correctionData,
  loan: loanData,
  investmentHolding: investmentHoldingData,
  valuationSnapshot: valuationSnapshotData,
  goal: goalData,
  netWorthSnapshot: netWorthSnapshotData,
  planAssumptions: planAssumptionsData,
} as const;

export type RecordKind = keyof typeof RECORD_SCHEMAS;
export const RECORD_KINDS = Object.keys(RECORD_SCHEMAS) as RecordKind[];
export const recordKind = z.enum(RECORD_KINDS as [RecordKind, ...RecordKind[]]);

/** Kinds whose content may not be edited after creation (source data). Delete (tombstone) remains possible. */
export const IMMUTABLE_KINDS: ReadonlySet<RecordKind> = new Set<RecordKind>(['statement', 'correction', 'sourceDocument']);

/** Foreign keys that must resolve to a live record in the same tenant (and, where present, the same currency). */
export const REFERENCES: Record<RecordKind, { field: string; target: RecordKind }[]> = {
  bankAccount: [],
  balanceSnapshot: [{ field: 'accountId', target: 'bankAccount' }],
  bankTransaction: [{ field: 'accountId', target: 'bankAccount' }],
  creditCard: [],
  cardSnapshot: [{ field: 'cardId', target: 'creditCard' }],
  cardTransaction: [{ field: 'cardId', target: 'creditCard' }, { field: 'linkedEntryId', target: 'cardTransaction' }],
  sourceDocument: [],
  statement: [{ field: 'cardId', target: 'creditCard' }],
  correction: [{ field: 'statementId', target: 'statement' }],
  loan: [{ field: 'cardId', target: 'creditCard' }],
  investmentHolding: [],
  valuationSnapshot: [{ field: 'holdingId', target: 'investmentHolding' }],
  goal: [],
  netWorthSnapshot: [],
  planAssumptions: [],
};

export const mutationSchema = z.strictObject({
  mutationId,
  kind: recordKind,
  recordId: id,
  baseVersion: z.number().int().min(0).max(1_000_000),
  operation: z.enum(['upsert', 'delete']),
  data: z.record(z.string(), z.unknown()).optional(),
});
export type MutationInput = z.infer<typeof mutationSchema>;

export const pushRequestSchema = z.strictObject({
  schemaVersion: z.number().int(),
  mutations: z.array(z.unknown()).min(1),
});
