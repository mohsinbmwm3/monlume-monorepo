# MonLume — Milestone A (native iOS/iPadOS prototype)

*See your money clearly.* Personal financial intelligence. Local-first SwiftUI app with fictional demo data. Formerly named FinPilot; renamed to MonLume. Saved data from the old `finpilot-state.json` file is read if present and never deleted. Spec: `MonLume_Claude_Build_Brief.md`.

## Status: written, NOT yet compiled or run
This code was written in a Linux sandbox with no Swift toolchain or Xcode. It has never been built, tested or run in a simulator. Expect a few compile errors on first build; fix them in Xcode (or paste them back to Claude).

## Set up
Requires Xcode 15+ (iOS 17 deployment target) and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

    brew install xcodegen
    cd MonLume        # this folder
    xcodegen           # generates MonLume.xcodeproj from project.yml
    open MonLume.xcodeproj

Set your team under Signing, pick an iPhone or iPad simulator, Run. Tests:

    xcodebuild test -scheme MonLume -destination "platform=iOS Simulator,name=iPhone 17 Pro"

(Adjust the simulator name to one you have installed.)

## What's implemented
- Welcome (Start with demo / Add my finances), five native tabs (adaptive sidebar on iPadOS 18+), overflow menu, settings sheet.
- Eclipse (dark) and Porcelain (light) via semantic tokens in `DesignSystem/DesignSystem.swift`; System/Light/Dark switch; hide balances.
- Home, Cards, Card detail (record payment, edit limit/balances), Card auditor (chart, breakdown, filter, evidence sheet), searchable ledger with category correction.
- Wealth (allocation chart, holdings, valuation edit, add holding, cash edit, known net worth), Plan hub, debt-free roadmap (live inputs, with/without bonus), EMI optimiser (editable closure quote, amortisation), purchase simulator, goals, payment calendar.
- Fin AI: deterministic `DemoAssistant` with sources and limitations.
- Domain calculators are pure (`Domain/Calculators.swift`); money is Int64 paise; every figure derives from one seed (`Data/DemoSeed.swift`).
- Persistence: JSON in Application Support behind a `FinanceRepository` protocol. Reset demo and delete-all both require confirmation.

## UI refinement (v0.3, in progress)
Home, Cards and Wealth are redesigned with custom components in `DesignSystem/FinancialComponents.swift` (themed `FPScroll` dashboards, `HistoryChart`, `CardTile`, `UtilizationMeter`, allocation donut). Plan and Fin AI are next, after you've inspected these three on a simulator.
- Demo history: `DemoSeed.snapshots()` holds six explicitly fictional month-end snapshots (Jun to Nov 2026). The newest point is never stored; it's computed live, so charts always tie to current balances. With no stored history, charts show an empty state with "Save today's snapshot".
- Hide balances: all amounts go through `MoneyText` or `AppStore.display`/`spoken`. Still unmasked until the Plan and Fin AI pass: roadmap caption, EMI schedule sheet, Fin AI answers.
- After pulling new files, re-run `xcodegen` so Xcode picks them up.

## Credit card debt reconciliation and cost of credit (v0.4)
The Card Auditor is now a Cost of Credit dashboard: month-by-month statement reconciliation, period filters (month, quarter, year,
lifetime, custom), card and charge-type breakdowns, drill-down to individual statement lines and their source evidence, and
explicit separation of charges billed, payments confirmed, outstanding balance and future EMI principal.
- Engine: `MonLume/Domain/Cards/Reconciliation.swift` (pure). Models: `Domain/Models/Statements.swift`. Screens: `Features/CardAuditor/Views/CostOfCreditViews.swift`.
- Contract for the backend: `contracts/API_CONTRACT.md`. Golden fixtures: `contracts/fixtures/`. Regenerate demo statements and fixtures with
  `python3 ios/tools/gen_demo_statements.py` (also an independent reference implementation of the rules).
- Demo statements are fictional and include two deliberate flaws: Orbit Nov has a ₹1,500 unexplained difference, and Atlas has no Nov statement.
- Statement import (PDF/CSV) is not built; non-demo data has no statements yet.
- After pulling, re-run `xcodegen` so new files are included.

## Deviations from the brief
- **No SwiftData yet.** Persistence is Codable JSON behind a repository protocol so it can be swapped. Reason: lower risk of uncompiled schema errors. No migration plan yet.
- Plain `.tabItem` tabs, not the iOS 18 `Tab` API.
- No home trend chart: the brief forbids invented trend points, and only one dated snapshot exists.
- iPad uses bounded readable width, not yet a NavigationSplitView or inspector.

## Not built
CSV/PDF import, reminders, XIRR UI (calculator exists and is tested), snowball/avalanche, saved scenarios, onboarding for manual transactions, localisation, UI tests, VoiceOver/Dynamic Type audit, screenshots.

## Data
`PersistedState { hasOnboarded, isDemo, data: FinanceData, prefs }` in `monlume-state.json`. Seed totals: exposure ₹6,72,000, limit ₹15,60,000 (43.08%), net charges ₹28,460, funding ₹7,71,000 (₹4,71,000 without bonus), portfolio ₹24,75,000 (+₹3,75,000, 17.86%), known net worth ₹20,88,000.

## Next
Milestone B: manual entry flows, CSV import preview, full date-based repayment simulation, golden fixture tests.

## Engineering docs
See docs/ARCHITECTURE.md, docs/SECURITY.md (release gates), docs/QA.md and docs/CURRENT_STATE.md.
