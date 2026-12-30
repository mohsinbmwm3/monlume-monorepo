import Foundation

enum InsightsMappingError: Error, Equatable {
    case inconsistentTotals(String)        // which figure didn't add up
    case unsupportedCurrency(String)
}

/// Pure conversion from wire DTOs to domain read models. Money goes through exact Int64 minor units only.
enum InsightsMapper {

    // MARK: /v1/me

    static func account(_ d: MeDTO) -> AccountStatus {
        AccountStatus(
            userID: d.user.userId,
            lifecycle: lifecycle(d.user.status),
            syncState: syncState(d.sync.state),
            consentVersion: d.sync.consentVersion,
            requiredConsentVersion: d.sync.requiredConsentVersion,
            syncEpoch: d.sync.epoch,
            wipePending: d.sync.wipePending,
            capabilities: d.capabilities,
            supportedSchemaVersions: d.supportedSchemaVersions)
    }

    static func lifecycle(_ s: String) -> AccountLifecycle {
        switch s {
        case "active": return .active
        case "deletion_pending": return .deletionPending
        case "deleted": return .deleted
        default: return .unknown(s)
        }
    }

    static func syncState(_ s: String) -> SyncState {
        switch s {
        case "enabled": return .enabled
        case "disabled": return .disabled
        case "not_enrolled": return .notEnrolled
        default: return .unknown(s)
        }
    }

    // MARK: /v1/overview

    static func overview(_ d: OverviewDTO) throws -> OverviewInsight {
        try requireINR(d.reportingCurrency)
        let nw = d.netWorth
        // The server's own arithmetic must hold. A mismatch is surfaced as an error instead of showing a wrong number.
        guard nw.assetsMinor.value - nw.liabilitiesMinor.value == nw.netWorthMinor.value else { throw InsightsMappingError.inconsistentTotals("netWorth") }

        return OverviewInsight(
            generatedAt: d.generatedAt.date,
            currency: d.reportingCurrency,
            isComplete: d.coverage.complete,
            warnings: d.coverage.warnings.map(warning),
            cash: OverviewInsight.Cash(
                total: d.cash.totalMinor.money, isComplete: d.cash.complete,
                accounts: d.cash.accounts.map { a in
                    OverviewInsight.Account(accountID: a.accountId, balance: a.balanceMinor?.money, balanceType: a.balanceType,
                                            asOf: a.asOf?.date, provenance: provenance(a.provenance), snapshotID: a.snapshotId)
                }),
            cards: OverviewInsight.Cards(
                knownExposure: d.cards.knownExposureMinor.money, isComplete: d.cards.complete,
                items: d.cards.items.map { c in
                    OverviewInsight.CardExposure(
                        cardID: c.cardId, exposure: c.exposureMinor?.money, knownPart: c.knownPartMinor.money, isComplete: c.complete,
                        missingComponents: c.missingComponents, pending: c.pendingMinor?.money, creditLimit: c.creditLimitMinor?.money,
                        issuerStatedOutstanding: c.issuerStatedOutstandingMinor?.money, issuerMinusEstimate: c.issuerMinusEstimateMinor?.money,
                        issuerReconciliation: issuerReconciliation(c.issuerReconciliation),
                        estimatedUtilizationBps: c.estimatedUtilizationBps?.value, issuerUtilizationBps: c.issuerUtilizationBps?.value)
                },
                limitGroups: d.cards.limitGroups.map { g in
                    OverviewInsight.LimitGroup(groupID: g.groupId, cardIDs: g.cardIds, creditLimit: g.creditLimitMinor?.money,
                                               exposure: g.exposureMinor?.money, isComplete: g.complete, mixedCurrency: g.mixedCurrency,
                                               estimatedUtilizationBps: g.estimatedUtilizationBps?.value)
                }),
            nonCardLoansOutstanding: d.loans.nonCardOutstandingMinor.money,
            cardLinkedLoanCount: d.loans.cardLinkedCount,
            nonCardLoanCount: d.loans.nonCardCount,
            investments: OverviewInsight.Investments(
                totalValue: d.investments.totalValueMinor.money, isComplete: d.investments.complete,
                holdings: d.investments.items.map { h in
                    OverviewInsight.Holding(holdingID: h.holdingId, value: h.valueMinor?.money, asOf: h.asOf?.date,
                                            absoluteReturnBps: h.absoluteReturnBps?.value, xirrBps: h.xirrBps?.value, xirrNote: h.xirrNote)
                }),
            netWorth: OverviewInsight.NetWorth(assets: nw.assetsMinor.money, liabilities: nw.liabilitiesMinor.money,
                                               netWorth: nw.netWorthMinor.money, isTrueTotal: nw.isTrueTotal))
    }

    // MARK: /v1/audit/charges

    static func chargesAudit(_ d: ChargesAuditDTO) throws -> ChargesAuditInsight {
        try requireINR(d.currency)
        let gross = d.interestMinor.value + d.feesMinor.value + d.taxesMinor.value
        guard gross == d.grossChargesMinor.value else { throw InsightsMappingError.inconsistentTotals("grossCharges") }
        guard gross - d.verifiedReversalsMinor.value == d.netChargesMinor.value else { throw InsightsMappingError.inconsistentTotals("netCharges") }
        return ChargesAuditInsight(
            cardID: d.cardId, from: d.from.date, to: d.to.date, currency: d.currency,
            charges: Calculators.AuditSummary(interest: d.interestMinor.money, fees: d.feesMinor.money, taxes: d.taxesMinor.money,
                                              reversals: d.verifiedReversalsMinor.money),
            grossCharges: d.grossChargesMinor.money, netCharges: d.netChargesMinor.money,
            confirmedPaid: d.confirmedPaidMinor.money, billedNotConfirmedPaid: d.billedNotConfirmedPaidMinor.money,
            chargeRecordIDs: d.references.charges, reversalRecordIDs: d.references.reversals,
            unverifiedReversalRecordIDs: d.references.unverifiedReversals,
            warnings: d.warnings.map(warning))
    }

    // MARK: /v1/cost-of-credit

    static func costOfCredit(_ d: CostOfCreditDTO, grouping: Reconciliation.Grouping = .month) throws -> CostOfCreditInsight {
        try requireINR(d.currency)
        let c = d.charges
        guard c.interestMinor.value + c.feesMinor.value + c.taxesMinor.value - c.reversalsMinor.value == c.netMinor.value else {
            throw InsightsMappingError.inconsistentTotals("charges.net")
        }
        var unknownCategories: [String] = []
        let categories: [Reconciliation.CategoryCost] = d.byCategory.compactMap { item in
            guard let cat = StatementCategory(rawValue: item.category) else { unknownCategories.append(item.category); return nil }
            return Reconciliation.CategoryCost(category: cat, amount: item.amountMinor.money, count: item.count)
        }
        return CostOfCreditInsight(
            currency: d.currency,
            excludedCurrencies: d.excludedCurrencies,
            charges: Calculators.AuditSummary(interest: c.interestMinor.money, fees: c.feesMinor.money, taxes: c.taxesMinor.money,
                                              reversals: c.reversalsMinor.money),
            confirmedPayments: d.confirmedPaymentsMinor.money,
            outstanding: d.outstandingMinor.money,
            futureEMIPrincipal: d.futureEmiPrincipalMinor.money,
            futureEMIPrincipalIsComplete: d.futureEmiPrincipalComplete,
            cardsWithKnownEMIPrincipal: d.futureEmiPrincipalCompleteness.knownCards,
            cardsWithUnknownEMIPrincipal: d.futureEmiPrincipalCompleteness.unknownCards,
            purchases: d.purchasesMinor.money,
            byCard: d.byCard.map { x in
                Reconciliation.CardCost(cardID: x.cardId, interest: x.interestMinor.money, fees: x.feesMinor.money,
                                        taxes: x.taxesMinor.money, reversals: x.reversalsMinor.money)
            },
            byCategory: categories,
            unrecognisedCategories: unknownCategories,
            byBucket: d.byBucket.map { b in
                Reconciliation.BucketCost(start: b.start.date, label: grouping.label(b.start.date), interest: b.interestMinor.money,
                                          fees: b.feesMinor.money, taxes: b.taxesMinor.money, reversals: b.reversalsMinor.money)
            },
            duplicatesExcluded: d.duplicatesExcluded, statementCount: d.statementCount,
            needsReviewCount: d.needsReviewCount, missingStatementCount: d.missingStatementCount,
            estimatedLineCount: d.estimatedLineCount)
    }

    // MARK: Helpers

    static func warning(_ w: WarningDTO) -> CoverageWarning { CoverageWarning(code: w.code, recordIDs: w.recordIds ?? []) }

    static func provenance(_ s: String?) -> Provenance { s.flatMap(Provenance.init(rawValue:)) ?? .unknown }

    static func issuerReconciliation(_ s: String) -> IssuerReconciliation {
        switch s {
        case "matches": return .matches
        case "differs": return .differs
        case "unavailable": return .unavailable
        default: return .unknown(s)
        }
    }

    /// Cost of credit and totals are INR only today; a different reporting currency is refused rather than mislabelled.
    private static func requireINR(_ c: String) throws {
        guard c == "INR" else { throw InsightsMappingError.unsupportedCurrency(c) }
    }
}
