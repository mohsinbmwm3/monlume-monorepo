# MonLume architecture

Feature-based MVVM with pragmatic Clean Architecture. Dependencies point inward: Features → Domain ← Data; Core and App wire things together.

```
MonLume/
  App/        entry, composition root (AppContainer), AppStore, SessionCoordinator, AppConfig, router
  Core/       DesignSystem, Security (crypto, keys, vault, record store), Utilities; Networking/Diagnostics reserved
  Domain/     Models, Money (Int64 paise), Reconciliation, Calculators. No UI, crypto or networking imports
  Data/       Repositories, Persistence (record mapper, migrator), Demo fixtures; Sync reserved
  Features/   Home, Cards, CardAuditor, Wealth, Plan, Assistant, Settings, Onboarding (Views; ViewModels pending)
```

Boundaries are checked by `tools/check_boundaries.sh`.

## Decisions
- `FinanceRepository` is the seam between app state and storage: plaintext file (demo), encrypted record store (vault), memory (tests). Every load returns `empty`, `loaded` or `failed`; a failed load never leads to an empty overwrite.
- `SessionCoordinator` owns lock state. `AppStore` holds in-memory data and is cleared on lock.
- Money is integer paise. Doubles appear only at chart and display boundaries.
- Statements are preserved as imported; reconciliation separates billed, paid, outstanding and future EMI, and marks verified, estimated and missing data. No payment is allocated to principal or interest without evidence.

## Not done yet
ViewModels for the feature screens (views still read `AppStore` directly), networking/sync layer, offline CRUD validation for every form, performance baselines, UI tests.
