# Current state (31 Dec 2026)

**Verified in the simulator and by automated tests, with synthetic data:** encrypted vault, unlock and relaunch; Home, Cards, Cost of credit, Wealth, Plan,
Assistant (demo) and Settings; cloud sync against the local backend (all 15 record types, conflicts, offline recovery, account isolation, wipe, deletion,
export); OAuth with PKCE against mocks; PDF and CSV statement import, sharing into the app, undo and data source labels.

**Not verified:** anything on a physical iPhone; live Cognito sign-in and sync with AWS; parsing of any real bank or card statement.

**Gated:** real data entry in Release builds (release gates in SECURITY.md). There is still no way to recover a vault after losing the device or deleting the app.

**Not built:** reminders, Excel files, scanned PDFs. **Out of scope:** credit bureau, Account Aggregator, Bharat Connect, investment provider and payment connections (`docs/DATA-SOURCES.md`).
