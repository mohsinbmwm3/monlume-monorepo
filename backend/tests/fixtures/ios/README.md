Copies of the canonical golden fixtures in the monorepo's `contracts/fixtures/` (fictional demo data, provenance `demo`), kept here so `backend/` installs and tests on its own.
`contracts/` owns them. Refresh with `scripts/sync-contracts.sh`; check for drift with `scripts/sync-contracts.sh --check`.
`tests/unit/golden.test.ts` fails on drift when run inside the monorepo, then runs the TypeScript engine against these copies.
