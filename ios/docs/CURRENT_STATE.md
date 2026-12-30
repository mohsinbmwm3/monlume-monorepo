# Current state (30 Dec 2026)

Verified by running code: Python generator and golden fixtures, the AES-GCM known-answer vector (Python `cryptography`), brace-balance scan, `tools/check_boundaries.sh`.

Written but **never compiled or run** (no Xcode in the authoring environment): all Swift, including the vault, record store, migrator, session coordinator and every test file.

Working design: demo data, Home, Cards, Cost of credit, Wealth, Plan, Assistant (demo), Settings.
Gated: real data entry (release gate in SECURITY.md).
Pending: ViewModels, sync layer, performance work, XCUITests, device verification.

Milestone D1 (30 Dec 2026): read-only networking layer, DTOs, mappers and a Debug-only local-backend screen are written (see NETWORKING.md). Statically checked against the backend's real responses; **not compiled or run**. Sync, outbox and live sign-in are not started.
