# MonLume — Claude Code master build brief
Version 0.2 · Native iOS & iPadOS prototype · 30 December 2026

Copy this entire document into Claude Code from the root of a NEW MonLume repository. It is a self-contained product, design and implementation brief. It supersedes the green visual palette in the previous MonLume blueprint while retaining the product and its core financial contracts.

## 1. Role, mission and scope

Act as a senior iOS engineer, product designer and financial-domain engineer. Build a complete, runnable, polished native iOS/iPadOS app called **MonLume**. Do not just produce a plan, static mockup or a web page. The first version is a local-first prototype using explicitly fictional demo data that can be edited and persisted. It must be useful offline.

Tagline: Your money. In focus.

Product proposition: a personal financial intelligence app that connects credit cards, EMI obligations, spending, income, investments and goals to answer practical financial questions with transparent, verifiable calculations. It is not a brokerage, payment service, rewards app or regulated advisory product.

Target users: salaried Indian professionals and households managing multiple cards, EMIs, investments and irregular employer payouts. Display INR by default; make locale/currency extensible.

Primary journey: onboard or try demo → review finances → inspect exactly what card charges cost → compare repayment options → adjust a debt-free target → record an external payment → see updated balances and forecast → review investment and goals.

Do not use the real personal finances of the app owner, their employer, their email or their financial account details in sample fixtures. Demo accounts must use fictional issuers or explicitly labeled demo data. No live services or credentials in this draft.

## 2. Native-first visual direction

The existing personal Resume Builder app is the reference for native interaction patterns, not a design to duplicate. The screenshots show native large navigation titles, adaptive iPad tabs, grouped system toolbar items, overflow menu, native search, SF Symbols, modal sheets, inset grouped forms, simple empty states, restrained indigo tint, light and dark mode. Retain that philosophy.

The finance app should be distinct, richer in carefully composed financial visualizations, but feel like it belongs on iOS. Choose **Eclipse** and **Porcelain** as two coordinated themes:

| Token | Dark / Eclipse | Light / Porcelain |
| --- | --- | --- |
| Canvas | System background, approximately #000000 or #101118 in custom hero region | System grouped background, approximately #F5F6FA |
| Primary surface | Semantic secondary system grouped background | #FFFFFF / semantic secondary grouped |
| Accent/tint | #A192FF (adjust contrast when needed) | #4C46E8 |
| Primary label | System label | System label |
| Secondary label | System secondaryLabel | System secondaryLabel |
| Chart highlight | #A192FF | #4C46E8 |
| Positive | Semantic accessible green | Semantic accessible green |
| Warning | Semantic accessible orange | Semantic accessible orange |
| Negative | Semantic accessible red | Semantic accessible red |

Avoid green as brand identity. Use positive/negative colors only semantically; pair them with text, signs, icons. Prefer native system materials over simulated glass or bespoke blur. A narrow accent palette creates consistency; avoid gradients everywhere, heavy shadows, multiple colorful icons, ornamental badges, and dashboard cards nested inside cards.

Use SF system typography, dynamic type and system weights. Large money hero number uses a rounded or default system design with monospaced digits. Money should be full INR on details and intelligently abbreviated in summaries. Use coherent 8-point spacing, approximately 16–24 pt content margins with adaptation for size class. Large touch targets, accessible contrast, plain-language labels, VoiceOver, reduced motion and right-to-left readiness. Use tint from semantic theme tokens, not hard-coded colors in feature screens. Never hard-code text to white on light mode.

Native controls before custom controls:
- TabView, Tab/TabSection where available, system adaptive tab behavior and NavigationStack/NavigationSplitView for detailed flows.
- NavigationTitle, toolbar item placements, native Menu, searchable, Button styles, List, Section, Form, LabeledContent, Picker, Toggle, ProgressView, ContentUnavailableView, ShareLink, fileImporter, sheets and confirmationDialog.
- Use Swift Charts for interactive financial charts; use accessibility labels and summaries for charts.
- SF Symbols with consistent weights; do not fabricate branded card artwork.
- Use the current installed Xcode SDK's native navigation/toolbars/material treatments. The app must gracefully adapt on older supported OS versions. Do not implement counterfeit system UI chrome or fake status bars. Use availability checks for newer APIs, not private APIs.
- Custom SwiftUI only where it adds real financial value: hero portfolio/cash summary, transaction breakdown graph, credit utilization bar, repayment timeline, monetary comparison, AI answer evidence cards.
- Native animations and haptics used sparingly. Respect Reduce Motion. Animate number changes and selection only when meaningful.
- Support system appearance by default, with optional System/Light/Dark settings. Use native forms for preferences and sheet-based editing.
- iPad: use adaptive native tabs/sidebars, split view for lists and inspector/details where appropriate; use responsive multi-column content, bounded readable width for long lists/forms, and chart/detail panels. Avoid stretching one phone card across the screen or leaving a large empty dashboard because a grid is fixed. Empty content uses ContentUnavailableView with relevant next action. Test portrait, landscape and multitasking. Use device-neutral labels such as “this device,” not “this phone.”

Signature design: dashboard with a bold financial figure, one interactive trend chart, a small number of meaningful metrics and one clear next action. Use a lightweight “Ask MonLume” card rather than an AI badge on every view.

## 3. Navigation and screen map

Five native tabs, each with a persistent independent navigation state:
1. Home — financial pulse, next obligation, monthly cash, audit insight.
2. Cards — credit cards, card detail, auditor, transaction ledger, source inspection.
3. Wealth — investment portfolio, holding detail and net worth.
4. Plan — EMI optimizer, debt roadmap, purchase simulator, cash flow, goals and payment calendar.
5. Fin AI — conversational insight and source evidence.

Use a toolbar overflow menu for import, settings, appearance, privacy, help, and export. Native sheet or detail push as context requires. Do not hide essential features under ambiguous icons. Every visible primary action must navigate or function; do not make dead buttons.

### Screen-level specification

| Screen | Essential layout and behavior for first build |
| --- | --- |
| Welcome | Minimal wordmark, short proposition, Start with demo / Add my finances; no signup requirement; one clear action. |
| Home | Native title; one large known net-worth figure with as-of label and trend (only if dated fixtures exist); cash, card exposure; next payment row; one contextual insight with detail link; accessible “hide balances.” Tapping metrics navigates to source view. |
| Cards | Total exposure, limit and utilization if known; per-card rows with billed, due date, utilization; card detail push; “Audit charges” action; period filter. |
| Card detail | Distinguish remaining billed amount, posted unbilled, future unbilled EMI principal, available limit, pending items. Recent ledger, historical utilization chart when data exists, EMI navigation. Edit limit and balance snapshot. |
| Credit card auditor | Selected statement period and card scope; large net charge hero; grouped breakdown interest, late fee, processing fee, taxes, reversals; itemized ledger with source. Filter and sort; verified vs estimated; no invented charges or refund guarantees. |
| Transaction ledger | Native searchable/list with merchant, date, amount, type, account and filter controls; category correction; source view; repayment/conversion/refund/fee classified separately. |
| EMI optimizer | List of active plans, annual rate, months remaining, balance. Detail with amortization schedule and editable closure quote, comparison of remaining all-in payments vs quote. No automatic closure or bank action. |
| Debt-free roadmap | Target month, available cash, required reserve, monthly income and expenses, optional one-time net bonus. Show projected funding gap and repayment path; explicitly label simplified projection and infeasibility. Save scenario, compare with/without bonus, avalanche/snowball as simulations only when sufficient data. |
| Purchase simulator | Cash vs regular EMI vs merchant subsidized EMI. Editable price, rate, tenure, fees, tax and upfront discount; realistic all-in cost, monthly installment and cash-flow effect. No automatic borrowing or purchases. |
| Cash flow | Monthly actual vs planned income and expenses, non-card loan obligations and recurring essentials. Editable future dates and one-time events. No double count of repayment transfers or salary. |
| Payment calendar | Ordered upcoming dues, dated amounts, minimum vs full due, overdue labels. Local reminders only with permission. Pending payment is not posted payment; allow verification/edit. |
| Investments | Current value, invested cost, absolute gain and annualized XIRR only when dated cash flows sufficient; asset class allocation; native list of sample holdings; edit valuation with date. No live-market claim. |
| Holding detail | Value, units, cost, valuation date, valid metric definitions, optionally dated entries. No personalized buy/sell recommendations. |
| Net worth | Known assets minus known liabilities; liquid vs illiquid; snapshots with valuation dates; avoid overlap between portfolio total and holdings; warn about incomplete coverage. |
| Financial goals | Add emergency fund, debt-free target, purchase, recurring savings; progress from explicit allocations, not double counted. Edit target amount/date. |
| Fin AI | Native conversational interface with suggested questions, readable answer and cited source IDs. v0 implements deterministic DemoAssistant, not pretend cloud AI. Unsupported questions honestly state limitations. |
| Evidence and sources | Sheet/detail view for source document ID, statement date, underlying transaction, formula and verification status. Show corrections and as-of date. |
| Import and review | Manual account/snapshot/transaction entry; local CSV picker for documented supported schema and preview before approval, dedupe and reconcile. For first release PDF import can be labeled planned; do not pretend extraction is available if absent. |
| Settings & privacy | Theme, currency, hide balances, local-demo label, reset demo data with confirmation, export/delete user data, AI settings availability and storage. Never imply cloud sync is configured. |

## 4. Financial contracts and example data

Use one coherent in-memory seed or SwiftData seed, not unrelated hardcoded numbers in each view. Every central value must be computed from domain models.

Seed fixture as-of 30 Dec 2026. All values illustrative INR:

| Card | Limit | Remaining billed | Posted unbilled | Future unbilled EMI principal | Exposure |
| --- | ---: | ---: | ---: | ---: | ---: |
| Aurora Card | 450000 | 110000 | 14000 | 45000 | 169000 |
| Atlas Card | 500000 | 42000 | 9000 | 20000 | 71000 |
| Horizon Card | 360000 | 38000 | 10000 | 281000 | 329000 |
| Orbit Card | 250000 | 44900 | 10100 | 48000 | 103000 |
| Total | 1560000 | 234900 | 43100 | 394000 | 672000 |

- Cash: 285000. Valuation of demo portfolio: 2475000; cost basis 2100000; absolute gain 375000 (+17.86%). Known net worth (cash and portfolio minus above card exposure) = 2088000. This deliberately excludes any unentered assets/liabilities.
- Card utilization totals: 672000 / 1560000 = 43.08% assuming independent verified limits. Horizon 329000 / 360000 = 91.39%.
- Historical audit fixture must include dated ledger records totaling: finance/interest 17840, other fees 6800, relevant taxes 4960, linked reversals 1140. Net billed charge = 28460. Do not call the net amount “paid” without payment allocation evidence.
- Plan example: monthly net salary 212000 and non-card monthly expenses/obligations 100000, so gross cash available for card debt before scheduled card payments is 112000 per month. Cash reserve 150000; optional one-time net bonus 300000 in March. Simplified remaining funds over three months = 285000 - 150000 + 3*112000 + 300000 = 771000; simple surplus vs current exposure 99000 before further interest/fees, timing effects and other changes. Without bonus = 471000, shortfall 201000 under the same assumptions. Do not promise March payoff based on this simple comparison.
- EMI fixture: make future principal total agree with each card's future EMI principal; include plan rows with plan IDs, principal, rate basis, billed/unbilled split, payment dates and a quote. Do not invent an exact amortization schedule if its rate, principal or dates are inconsistent. Mark illustrative estimates.
- Sample transactions, source IDs, card limits, valuation dates and payment due dates must tie out. Do not add random trend points if they contradict the end balance.

Important equations:
- statement closing = opening + debits - credits, with explicit direction and cycle;
- card exposure = remaining billed + posted unbilled + future unbilled principal (only if fields are disjoint); display pending separately;
- utilization = issuer-defined exposure / credit limit, with shared facility deduplication; unknown limit is unknown;
- net billed charges = interest + fees + attributable taxes - linked reversals; scheduled and actually paid charges are different;
- EMI formula for nominal monthly r and tenure n: payment = principal*r*(1+r)^n/((1+r)^n-1), zero-rate branch payment=principal/n; contractual rounding and fees handled explicitly; quote takes precedence;
- closure saving estimate = all-in remaining scheduled payments minus all-in closure quote (include tax/fees/accrued interest/subsidy adjustment); negative value is allowed;
- absolute portfolio return = (current value - cost)/cost when cost is positive; XIRR only if dated cash flows and terminal valuation exist and solver succeeds; show unavailable otherwise;
- roadmap = dated inflows/outflows with reserve floor and minimum payment obligations; simplified funding comparison cannot claim exact payoff date. If no rate or schedule, flag assumption. Never double count billed installments already in card due.
- Payment is a transfer, not consumption; EMI conversion reclassifies purchase rather than creating a second purchase. Link refund and reimbursements separately, prevent duplicated imports.

## 5. Swift architecture

Native SwiftUI, SwiftData and Swift Charts. Use Swift concurrency and Observation where supported; support iOS/iPadOS 17+ as a working baseline unless the user changes it. Check locally installed Xcode versions and simulator targets, validate deployment and availability. Use system framework APIs as much as possible; no React Native, Flutter, WebView or large third-party UI systems.

Clean feature boundaries; domain calculators pure functions independent of UI and SwiftData. Suggested structure:

    MonLume/
      App/MonLumeApp.swift, AppRoot.swift, AppRouter.swift
      DesignSystem/Theme.swift, MoneyText.swift, InsightRow.swift, FinancialHero.swift, UtilizationBar.swift, MetricRow.swift
      Domain/Models/, Money/, Calculators/, Validation/
      Data/SwiftDataModels/, Repositories/, DemoSeed/, Import/
      Features/Onboarding/, Home/, Cards/, Auditor/, Transactions/
      Features/Wealth/, Plan/, EMIs/, CashFlow/, Goals/, FinAI/, Settings/
      Services/AssistantProvider.swift, DemoAssistant.swift, ImportService.swift, ExportService.swift, ReminderService.swift
      Resources/Assets.xcassets, Localizable.xcstrings
      MonLumeTests/
      MonLumeUITests/
      README.md

Money stored as integer minor units (Int64 paise) or carefully validated Decimal; do not persist binary Double money. Floating point can be used for chart coordinates and numeric solving with explicit rounding at domain outputs. Use strongly typed IDs and currency, signed ledger postings, Date/timezone handling, provenance enum (demo/verified/manual/estimated/unknown), source ID, revision and as-of timestamp. SwiftData model schema versioning and migration plan. Repository protocol for replaceable data source. Separate immutable imported source data and user corrections. Preview fixtures and in-memory stores for tests.

Domain model minimum: Account/Facility, BalanceSnapshot, Statement, SourceRecord, Transaction, MatchLink, EMIPlan, ClosureQuote, Holding, Valuation, DatedCashFlow, IncomeExpenseEvent, Goal, Scenario, Preferences. Relationship UUIDs and uniqueness rules. Use deterministic ID fixtures and avoid reseeding after changes. Record action updates all derived views, persist across launch, safely reset demo with confirmation.

## 6. Implementation sequence for Claude Code

Do not try to implement every future integration at once. Work in vertical slices with build verification; do not overwrite existing unrelated code or generate an unrelated app in an existing Resume Builder repository.

**Milestone A (first visual draft and native functionality, implement now):**
1. Inspect repository and installed Xcode. If empty, scaffold valid iOS/iPadOS SwiftUI Xcode project with an appropriate scheme and tests. If project exists, preserve actual configuration and propose minimal changes.
2. Implement native tabs, theme and responsive layout, onboarding with demo seed; demo reset.
3. Make five tab roots polished. Implement cards → detail → auditor → transaction source drilldown, and plan → EMI calculator/roadmap with live input and persist.
4. Implement wealth/net-worth with local editable data, native search/filter, settings and deterministic insight responses. Ensure first-run empty and demo populated modes are both coherent.
5. Add sample source evidence and explicit “Demo data” status. Add preview/test fixtures. App starts successfully and functions offline.
6. Verify build and test with xcodebuild or the actual available tooling. Open simulator if possible, capture screenshots at common iPhone and iPad sizes light/dark and inspect for clipped content. If unavailable, state exactly what wasn't verified.

**Milestone B (second iteration):**
- Manual input flows for accounts, investments, ledger transactions and EMI plans with validation, CSV import preview/confirm, export, due reminders, goal editing and recurrence.
- Full amortization and date-based repayment simulation. Add golden fixture tests for reconciliation, loan types and fee policies. Real PDF import stays separate until tested with user-provided redacted statements.

**Milestone C (later production capabilities, spec only for now):**
- PDFKit-based issuer statement adapters, optionally OCR via Vision, transient PDF unlock in memory, document hash and page linkage, reconciliation review and duplicate prevention. Unsupported statement layouts fail closed; never silently guess.
- AI provider abstraction: on-device capability detection as available, cloud assistant through a server-mediated, consented flow; on-device-only or off mode. Never silently transmit documents to cloud. AI calls typed calculators and scoped queries, not raw database writes or money movement. Return source links, limitations, missing data, assumptions; no personalized securities trading recommendation.
- Auth + encrypted sync, server-side tenant isolation, permissions, deletion and logs. Consider Spring Boot/Postgres later, and native Android Jetpack Compose with shared Kotlin Multiplatform financial domain after contracts are stable.
- Gmail consent and eligibility/security review, licensed/eligible data access integrations, optional secure portfolio imports, regulatory review before production. No real payment functionality without required approvals and user authorization.

## 7. Test, acceptance and delivery

At minimum tests (add more as needed):
- demo account exposure 672000, independent limit 1560000, 43.08% utilization;
- audit 17840 + 6800 + 4960 - 1140 = 28460;
- payment reduces card balance and cash only once, spending total unchanged; installment conversion and refund linked not double counted;
- shared limits, zero/unknown limit, missing dates, partial payments, duplicate import, bad CSV, unsupported file, negative saving;
- zero-rate EMI, positive-rate EMI, invalid inputs, contractual rounding, quote expires; no default exact closure quote;
- simple funding scenario 771000 vs 672000 and no-bonus shortfall 201000; do not conflate a “funding surplus” with a verified payoff date;
- investment gain 375000 and return 17.86%; XIRR unavailable without dated flows;
- local demo persists; reset requires confirmation; no real records mixed into demo;
- large type, VoiceOver labels, contrast, reduced-motion, keyboard, native back navigation, system search, sheets, iPad compact/expanded layouts.

Definition of done for first draft: build runs in Xcode; app opens without sign-in; five tabs and important detail screens actually navigate; audit metrics derive from seed; changing a supported input updates calculations and persists; correct demo/estimated/unknown labels; native light/dark appearance; no dead primary actions, no secrets and no live financial integration. If a later feature is not built, label it clearly and keep it out of the primary interactive workflow. Do not simulate success for unimplemented features.

Provide a concise implementation report with files changed, exact build/test commands executed, observed test results, screenshot paths if available, decisions and limitations. Keep README with local setup, supported OS, data schema, demo reset, implementation status and next milestone.

## 8. Iteration script after first draft

After the app compiles, use these follow-up prompts independently:

A. “Review every screen in light and dark mode on iPhone and iPad. Replace unnecessary custom UI with native SwiftUI controls. Improve hierarchy, spacing, typography, and visual balance. Make Home, Cards and Audit feel like a premium financial app while keeping grouped menus and forms native. Do not change financial formulas or data. Provide verified before/after screenshots if possible.”

B. “Focus on the three flagship flows: Credit Card Auditor, EMI Optimizer and Debt-Free Roadmap. Verify end-to-end navigation and calculations with fixtures. Show source records and distinguish actual billed charges, paid charges and future scheduled estimates. Add regression tests for any issue found.”

C. “Audit all data mutations. Manual entry, correction, payment recording, duplicate import and demo reset must have validated, undoable where appropriate, and auditable behavior. Do not add cloud integration yet.”

D. “Implement a real bank statement import pipeline only for explicitly provided redacted sample PDFs. Build one adapter at a time, preserve page-level provenance, and require user review before committing. Do not use real personal data in fixtures.”

E. “Create a read-only assistant provider behind the deterministic calculation service, with clear data-source citations and consent-aware routing. Keep demo mode functional offline. No API keys in app source. Never invent missing balances, fees or financial advice.”

Start implementing Milestone A now. First report the repository structure/available toolchain and a brief execution plan, then make changes, build, test, and report actual results.
