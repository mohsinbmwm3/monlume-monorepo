/**
 * Fictional data ONLY. All names, amounts and identifiers are invented. Ids are fixed (and opaque, like the iOS ids)
 * so the iOS team can rely on them in fixtures. Provenance is never `demo` here: the backend rejects demo data.
 */
export const IDS = {
  account: 'acct-everyday',
  snapshot: 'bal-everyday-20261230',
  card: 'card-aurora',
  card2: 'card-aurora-addon',
  limitGroup: 'limit-aurora',
  cardSnapshot: 'snap-aurora-20261230',
  fee: 'ent-fee-1',
  interest: 'ent-int-1',
  tax: 'ent-tax-1',
  reversal: 'ent-rev-1',
  statement: 'stmt-aurora-202612',
  source: 'src-aurora-1226',
  loan: 'loan-personal',
  emi: 'emi-aurora-phone',
  holding: 'hold-index',
  valuation: 'val-index-20261230',
  goal: 'goal-emergency',
  plan: 'plan',
  nwSnapshot: 'nw-20261230',
} as const;

const mid = (n: number) => `00000000-0000-4000-8000-${n.toString().padStart(12, '0')}`;

export function seedMutations() {
  let n = 0;
  const mut = (kind: string, recordId: string, data: Record<string, unknown>) => ({ mutationId: mid(++n), kind, recordId, baseVersion: 0, operation: 'upsert', data });
  const P = { provenance: 'manual' } as const;
  const line = (i: number, over: Record<string, unknown>): Record<string, unknown> => ({ id: `ln-aurora-12-${String(i).padStart(2, '0')}`, statementId: IDS.statement, cardId: IDS.card, provenance: 'manual', sourceRef: `p1 · line ${i}`, ...over });
  return [
    mut('bankAccount', IDS.account, { institutionName: 'Demo Bank', displayName: 'Everyday account', lastFour: '0000', currency: 'INR', accountType: 'savings' }),
    mut('balanceSnapshot', IDS.snapshot, { accountId: IDS.account, balanceMinor: '28500000', currency: 'INR', balanceType: 'ledger', asOf: '2026-12-30T12:00:00Z', ...P }),
    mut('creditCard', IDS.card, { name: 'Aurora Travel Card', issuer: 'Demo Bank', maskedSuffix: '1111', currency: 'INR', limitGroupId: IDS.limitGroup }),
    mut('creditCard', IDS.card2, { name: 'Aurora Add-on Card', issuer: 'Demo Bank', currency: 'INR', limitGroupId: IDS.limitGroup }),
    mut('cardSnapshot', IDS.cardSnapshot, { cardId: IDS.card, currency: 'INR', creditLimitMinor: '30000000', remainingBilledMinor: '4250000', postedUnbilledMinor: '1200000', futureEmiPrincipalMinor: '6000000', pendingMinor: '150000', statementDate: '2026-12-15', dueDate: '2027-01-04', asOf: '2026-12-30T08:00:00Z', ...P }),
    mut('cardTransaction', IDS.fee, { cardId: IDS.card, date: '2026-12-10', title: 'Annual fee (fictional)', amountMinor: '59000', kind: 'fee', category: 'annualFee', currency: 'INR', status: 'billed', ...P }),
    mut('cardTransaction', IDS.interest, { cardId: IDS.card, date: '2026-12-12', title: 'Finance charge', amountMinor: '82500', kind: 'interest', category: 'financeInterest', currency: 'INR', status: 'billed', paidOn: '2026-12-20', ...P }),
    mut('cardTransaction', IDS.tax, { cardId: IDS.card, date: '2026-12-12', title: 'GST on charges', amountMinor: '25500', kind: 'tax', category: 'gst', currency: 'INR', status: 'billed', ...P }),
    mut('cardTransaction', IDS.reversal, { cardId: IDS.card, date: '2026-12-18', title: 'Annual fee reversal', amountMinor: '59000', kind: 'reversal', category: 'reversal', currency: 'INR', status: 'posted', linkedEntryId: IDS.fee, provenance: 'verified' }),
    mut('sourceDocument', IDS.source, { title: 'Aurora statement Dec 2026 (fictional)', statementDate: '2026-12-15', note: 'Synthetic' }),
    mut('statement', IDS.statement, {
      cardId: IDS.card, currency: 'INR', periodStart: '2026-11-16', periodEnd: '2026-12-15', dueDate: '2027-01-04',
      openingMinor: '3000000', printedClosingMinor: '3254500', sourceId: IDS.source, provenance: 'manual',
      lines: [
        line(1, { date: '2026-11-20', title: 'Travel booking', amountMinor: '1500000', direction: 'debit', category: 'purchase' }),
        line(2, { date: '2026-12-01', title: 'Bill payment from bank', amountMinor: '1500000', direction: 'credit', category: 'payment' }),
        line(3, { date: '2026-12-10', title: 'Annual fee', amountMinor: '59000', direction: 'debit', category: 'annualFee' }),
        line(4, { date: '2026-12-12', title: 'Finance charge', amountMinor: '82500', direction: 'debit', category: 'financeInterest' }),
        line(5, { date: '2026-12-12', title: 'GST on charges', amountMinor: '25500', direction: 'debit', category: 'gst' }),
        line(6, { date: '2026-12-14', title: 'Annual fee reversal', amountMinor: '59000', direction: 'credit', category: 'reversal', linkedLineId: 'ln-aurora-12-03' }),
        line(7, { date: '2026-12-14', title: 'Groceries', amountMinor: '146500', direction: 'debit', category: 'purchase' }),
      ],
    }),
    mut('loan', IDS.loan, { name: 'Demo personal loan', lenderName: 'Demo Lender', currency: 'INR', remainingPrincipalMinor: '45000000', annualRateBps: 1150, monthsRemaining: 30, status: 'active', asOf: '2026-12-30T08:00:00Z', provenance: 'estimated' }),
    mut('loan', IDS.emi, { name: 'Phone EMI', cardId: IDS.card, currency: 'INR', remainingPrincipalMinor: '6000000', annualRateBps: 1400, monthsRemaining: 10, status: 'active', provenance: 'manual' }),
    mut('investmentHolding', IDS.holding, { name: 'Demo index fund', assetClass: 'mutualFund', currency: 'INR', costMinor: '15000000', flowsComplete: true, flows: [{ date: '2025-01-05', amountMinor: '-10000000' }, { date: '2025-07-05', amountMinor: '-5000000' }], provenance: 'manual' }),
    mut('valuationSnapshot', IDS.valuation, { holdingId: IDS.holding, valueMinor: '17250000', currency: 'INR', asOf: '2026-12-30T00:00:00Z', ...P }),
    mut('goal', IDS.goal, { title: 'Demo emergency fund', currency: 'INR', targetMinor: '60000000', allocatedMinor: '28500000', targetDate: '2027-12-31' }),
    mut('netWorthSnapshot', IDS.nwSnapshot, { date: '2026-12-30', currency: 'INR', cashMinor: '28500000', portfolioMinor: '17250000', portfolioCostMinor: '15000000', cardExposureMinor: '11450000', ...P }),
    mut('planAssumptions', IDS.plan, { currency: 'INR', monthlyNetSalaryMinor: '9500000', monthlyNonCardExpensesMinor: '4200000', cashReserveMinor: '10000000', oneTimeBonusMinor: '0', includeBonus: false, months: 6 }),
  ];
}
