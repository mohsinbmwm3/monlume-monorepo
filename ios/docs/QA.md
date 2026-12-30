# QA

## Commands
```
xcodegen generate
tools/check_boundaries.sh
xcodebuild test -scheme MonLume -destination 'platform=iOS Simulator,name=iPhone 16'
python3 tools/gen_demo_statements.py   # regenerates demo seed and golden fixtures
```

## Results to date
| Check | Result |
|---|---|
| Boundary script | Pass |
| Statement generator and golden totals | Pass |
| Known-answer envelope (Python reference) | Generated; Swift test not run |
| xcodebuild build | **Not run** |
| Unit tests (Calculator, Series, Reconciliation, VaultCrypto, KeyManagement, VaultSession, EncryptedRecordStore, Migration, AppStore fail-safe, Money) | **Not run** |
| UI tests | Not written |
| Physical-device checks (Keychain, biometrics, Data Protection, backup exclusion) | **Not run** |

Expect a few compile errors on first build; fix them before trusting any test result.
