Read-only copies of the iOS repo's `docs/fixtures/golden-*.json` (fictional demo data, provenance `demo`), copied 2026-12-30 so this repo builds independently.
The iOS repo owns them. `tests/unit/golden.test.ts` compares these copies with the sibling iOS checkout when it exists and fails on drift, then runs the TypeScript engine against them.
