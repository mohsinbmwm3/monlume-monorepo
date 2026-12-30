# Financial correctness review

Scope: monetary precision, currency isolation, rounding, duplicates, EMI double counting, statement reconciliation, reversals. Fictional data only.

| Topic | Finding | Resolution | Test |
| --- | --- | --- | --- |
| Precision | Amounts are integer minor units as `bigint`; wire format is a decimal string; bound is 1e14. A malformed amount once caused a 500 (BigInt on an unchecked string). | `big()` never throws; malformed values are 400. Pattern is exact in code and OpenAPI. | precision, money |
| Rounding | Ratios (utilisation, APR) are rounded half away from zero to basis points and used for display only. XIRR uses floats for the rate only. | Documented; money never passes through a float. | money, domain |
| Currency isolation | Sums across currencies would be meaningless. A first golden run summed USD statements into INR cost-of-credit. | Cost-of-credit is INR-only and reports `excludedCurrencies`. Limit groups with mixed currencies are not totalled. Children must match the parent currency. | golden, statements |
| Duplicate transactions | Genuine repeat charges exist, so silent dropping is wrong. | Possible duplicates are counted and flagged, never removed. | statements, overview |
| EMI double counting | A converted EMI appears as a charge and as a loan. | Mismatch against the card's EMI principal raises `EMI_PRINCIPAL_MISMATCH`; future principal is unknown (omitted) when not stated. | statements |
| Statement reconciliation | Issuer-stated outstanding may differ from the estimate. | Reported as `issuerMinusEstimateMinor`; never repaired or overwritten. | golden, overview |
| Reversals | A reversal could erase a charge it does not match. | Only `verified` reversals count, capped per linked charge; unlinked reversals and negative net are flagged. | statements |
| Billed vs paid | Billed amount is not payment. | Charges attributed to the statement `periodEnd`; billed is not treated as paid. | golden |
| Entries without status | Legacy entries lack `status`. | Treated as billed. | statements |

## Residual risk

- The engine is verified against the iOS golden fixtures, not against any real statement.
- A semantically wrong but valid number cannot be detected; views flag unverified provenance.
- Corrections are stored but not applied by the engine.
