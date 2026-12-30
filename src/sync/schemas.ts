import { z } from 'zod';
import { MINOR_PATTERN, MINOR_MAX, SUPPORTED_CURRENCIES } from '../domain/money.js';
import { SOURCE_TYPES } from '../domain/source.js';

export const SCHEMA_VERSION = 1;

const id = z.uuid();
const currency = z.enum(SUPPORTED_CURRENCIES);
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
/** Signed amount (e.g. a ledger balance that may be overdrawn, or a cash flow). */
export const minorSigned = minorBase;
export const minorNonNeg = minorBase.refine((s) => (big(s) ?? -1n) >= 0n, 'must be >= 0');
export const minorPositive = minorBase.refine((s) => (big(s) ?? 0n) > 0n, 'must be > 0');

const source = z.enum(SOURCE_TYPES);
const provenance = {
  source,
  sourceRef: text(200).optional(),
  reconciliation: z.enum(['unreconciled', 'reconciled', 'disputed']).optional(),
};

export const bankAccountData = z.strictObject({
  institutionName: text(80),
  displayName: text(80),
  lastFour: last4.optional(),
  currency,
  accountType: z.enum(['savings', 'current', 'wallet', 'other']),
});

export const balanceSnapshotData = z.strictObject({
  accountId: id,
  balanceMinor: minorSigned,
  currency,
  balanceType: z.enum(['ledger', 'available']),
  asOf: timestamp,
  ...provenance,
});

export const creditCardData = z.strictObject({
  issuer: text(80),
  nickname: text(80),
  maskedSuffix: last4.optional(),
  currency,
  /** Cards sharing a limit use the same group id; omit for independent limits. */
  limitGroupId: id.optional(),
});

export const cardStatementData = z
  .strictObject({
    cardId: id,
    currency,
    statementDate: isoDate,
    dueDate: isoDate,
    creditLimitMinor: minorNonNeg,
    // Unknown amounts are omitted (never zero).
    remainingBilledMinor: minorNonNeg.optional(),
    postedUnbilledMinor: minorNonNeg.optional(),
    futureEmiPrincipalMinor: minorNonNeg.optional(),
    pendingMinor: minorNonNeg.optional(),
    issuerStatedOutstandingMinor: minorNonNeg.optional(),
    asOf: timestamp,
    ...provenance,
  })
  .refine((v) => v.dueDate >= v.statementDate, { path: ['dueDate'], message: 'dueDate before statementDate' });

export const cardTransactionData = z
  .strictObject({
    cardId: id,
    kind: z.enum(['purchase', 'refund', 'payment', 'interest', 'fee', 'tax', 'feeReversal']),
    amountMinor: minorPositive,
    currency,
    date: isoDate,
    status: z.enum(['pending', 'posted', 'billed']),
    paidOn: isoDate.optional(),
    linkedRecordId: id.optional(),
    verified: z.boolean().optional(),
    label: text(80).optional(),
    ...provenance,
  })
  .refine((v) => v.paidOn === undefined || v.status === 'billed', { path: ['paidOn'], message: 'paidOn requires billed' });

const installment = z.strictObject({
  dueDate: isoDate,
  principalMinor: minorNonNeg,
  interestMinor: minorNonNeg,
  status: z.enum(['scheduled', 'paid', 'overdue']),
});

export const loanData = z.strictObject({
  name: text(80),
  lenderName: text(80),
  /** Present for a card-linked EMI; absent for a non-card loan. */
  cardId: id.optional(),
  currency,
  outstandingPrincipalMinor: minorNonNeg,
  annualRateBps: z.number().int().min(0).max(10_000).optional(),
  status: z.enum(['active', 'closed', 'foreclosed']),
  installments: z.array(installment).max(120).optional(),
  verifiedLenderQuote: z
    .strictObject({ amountMinor: minorNonNeg, quoteDate: isoDate, expiresOn: isoDate.optional() })
    .optional(),
  asOf: timestamp,
  ...provenance,
});

export const investmentHoldingData = z.strictObject({
  name: text(80),
  assetClass: z.enum(['equity', 'debt', 'mutualFund', 'gold', 'other']),
  currency,
  flows: z.array(z.strictObject({ date: isoDate, amountMinor: minorSigned })).max(200).optional(),
  flowsComplete: z.boolean().optional(),
});

export const valuationSnapshotData = z.strictObject({
  holdingId: id,
  valueMinor: minorNonNeg,
  currency,
  asOf: timestamp,
  ...provenance,
});

export const goalData = z.strictObject({
  name: text(80),
  currency,
  targetMinor: minorPositive,
  currentMinor: minorNonNeg.optional(),
  targetDate: isoDate.optional(),
});

export const RECORD_SCHEMAS = {
  bankAccount: bankAccountData,
  balanceSnapshot: balanceSnapshotData,
  creditCard: creditCardData,
  cardStatement: cardStatementData,
  cardTransaction: cardTransactionData,
  loan: loanData,
  investmentHolding: investmentHoldingData,
  valuationSnapshot: valuationSnapshotData,
  goal: goalData,
} as const;

export type RecordKind = keyof typeof RECORD_SCHEMAS;
export const RECORD_KINDS = Object.keys(RECORD_SCHEMAS) as RecordKind[];
export const recordKind = z.enum(RECORD_KINDS as [RecordKind, ...RecordKind[]]);

/** Foreign-key references that must resolve inside the same tenant. */
export const REFERENCES: Record<RecordKind, { field: string; target: RecordKind }[]> = {
  bankAccount: [],
  balanceSnapshot: [{ field: 'accountId', target: 'bankAccount' }],
  creditCard: [],
  cardStatement: [{ field: 'cardId', target: 'creditCard' }],
  cardTransaction: [{ field: 'cardId', target: 'creditCard' }],
  loan: [{ field: 'cardId', target: 'creditCard' }],
  investmentHolding: [],
  valuationSnapshot: [{ field: 'holdingId', target: 'investmentHolding' }],
  goal: [],
};

export const mutationSchema = z.strictObject({
  mutationId: id,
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
