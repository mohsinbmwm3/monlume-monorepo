/**
 * Fictional demo data ONLY. All names, amounts and identifiers are invented.
 * Ids are fixed so the iOS team can rely on them in fixtures.
 */
export const IDS = {
  account: '6d4b3e03-f97d-4884-8259-5e7ef2166fa5',
  snapshot: '69a02f3b-b009-4c0b-a2d0-a8ea64bd6386',
  card: '11111111-1111-4111-8111-111111111111',
  card2: '11111111-1111-4111-8111-222222222222',
  limitGroup: '33333333-3333-4333-8333-333333333333',
  statement: '22222222-2222-4222-8222-222222222222',
  fee: '44444444-4444-4444-8444-444444444441',
  interest: '44444444-4444-4444-8444-444444444442',
  tax: '44444444-4444-4444-8444-444444444443',
  reversal: '44444444-4444-4444-8444-444444444444',
  loan: '55555555-5555-4555-8555-555555555555',
  holding: '66666666-6666-4666-8666-666666666666',
  valuation: '77777777-7777-4777-8777-777777777777',
  goal: '88888888-8888-4888-8888-888888888888',
} as const;

const m = (n: number) => `00000000-0000-4000-8000-${n.toString().padStart(12, '0')}`;

export function seedMutations() {
  let n = 0;
  const mut = (kind: string, recordId: string, data: Record<string, unknown>) => ({
    mutationId: m(++n), kind, recordId, baseVersion: 0, operation: 'upsert', data,
  });
  return [
    mut('bankAccount', IDS.account, { institutionName: 'Demo Bank', displayName: 'Everyday account', lastFour: '0000', currency: 'INR', accountType: 'savings' }),
    mut('balanceSnapshot', IDS.snapshot, { accountId: IDS.account, balanceMinor: '28500000', currency: 'INR', balanceType: 'ledger', asOf: '2026-12-30T12:00:00Z', source: 'manual' }),
    mut('creditCard', IDS.card, { issuer: 'Demo Bank', nickname: 'Demo Travel Card', maskedSuffix: '1111', currency: 'INR', limitGroupId: IDS.limitGroup }),
    mut('creditCard', IDS.card2, { issuer: 'Demo Bank', nickname: 'Demo Add-on Card', currency: 'INR', limitGroupId: IDS.limitGroup }),
    mut('cardStatement', IDS.statement, {
      cardId: IDS.card, currency: 'INR', statementDate: '2026-12-15', dueDate: '2027-01-04', creditLimitMinor: '30000000',
      remainingBilledMinor: '4250000', postedUnbilledMinor: '1200000', futureEmiPrincipalMinor: '6000000', pendingMinor: '150000',
      asOf: '2026-12-30T08:00:00Z', source: 'manual',
    }),
    mut('cardTransaction', IDS.fee, { cardId: IDS.card, kind: 'fee', amountMinor: '59000', currency: 'INR', date: '2026-12-10', status: 'billed', source: 'manual', label: 'Annual fee (fictional)' }),
    mut('cardTransaction', IDS.interest, { cardId: IDS.card, kind: 'interest', amountMinor: '82500', currency: 'INR', date: '2026-12-12', status: 'billed', paidOn: '2026-12-20', source: 'manual' }),
    mut('cardTransaction', IDS.tax, { cardId: IDS.card, kind: 'tax', amountMinor: '25500', currency: 'INR', date: '2026-12-12', status: 'billed', source: 'manual' }),
    mut('cardTransaction', IDS.reversal, { cardId: IDS.card, kind: 'feeReversal', amountMinor: '59000', currency: 'INR', date: '2026-12-18', status: 'posted', linkedRecordId: IDS.fee, verified: true, source: 'verified' }),
    mut('loan', IDS.loan, { name: 'Demo personal loan', lenderName: 'Demo Lender', currency: 'INR', outstandingPrincipalMinor: '45000000', annualRateBps: 1150, status: 'active', asOf: '2026-12-30T08:00:00Z', source: 'estimated' }),
    mut('investmentHolding', IDS.holding, {
      name: 'Demo index fund', assetClass: 'mutualFund', currency: 'INR', flowsComplete: true,
      flows: [{ date: '2025-01-05', amountMinor: '-10000000' }, { date: '2025-07-05', amountMinor: '-5000000' }],
    }),
    mut('valuationSnapshot', IDS.valuation, { holdingId: IDS.holding, valueMinor: '17250000', currency: 'INR', asOf: '2026-12-30T00:00:00Z', source: 'manual' }),
    mut('goal', IDS.goal, { name: 'Demo emergency fund', currency: 'INR', targetMinor: '60000000', currentMinor: '28500000', targetDate: '2027-12-31' }),
  ];
}
