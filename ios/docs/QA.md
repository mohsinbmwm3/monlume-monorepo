# QA

## Commands
```
# from the ios/ directory of the monorepo
xcodegen generate
bash tools/check_boundaries.sh
xcodebuild test -scheme MonLume -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
python3 tools/gen_demo_statements.py   # regenerates demo seed and contracts/fixtures (then run scripts/sync-contracts.sh)
```

## Results to date
| Check | Result |
|---|---|
| Boundary script | Pass |
| Statement generator and golden totals | Pass |
| Known-answer envelope (Python reference) | Generated; Swift test not run |
| xcodebuild build | **Not run** |
| Unit tests (Calculator, Series, Reconciliation, VaultCrypto, KeyManagement, VaultSession, EncryptedRecordStore, Migration, AppStore fail-safe, Money) | **Not run** |
| Networking unit tests (client, retries, cancellation, config, auth, DTOs, mapper, repository, view model) | Written; **not run** |
| Local-backend integration tests | Written; skip when the server is down; **not run** |
| `scripts/check-wire-contract.py` (Swift DTOs vs 4 examples and the live local backend, 9 responses) | Pass |
| Local backend endpoints checked with curl | Pass (see NETWORKING.md) |
| UI tests | Not written |
| Physical-device checks (Keychain, biometrics, Data Protection, backup exclusion) | **Not run** |

Expect a few compile errors on first build; fix them before trusting any test result.
