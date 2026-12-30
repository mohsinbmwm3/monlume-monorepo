# iOS networking and backend integration (milestone D1)

Status: **authored and statically checked; not compiled or run.** Read-only. No sync, no outbox, no live sign-in.

## Layers

```
Features/Integration (view model, Debug view)
        │ InsightsRepository (protocol)         Domain/Insights  ← read models; reuse AuditSummary, CardCost, BucketCost
Data/Remote  (APIInsightsRepository, InsightsMapper)  ← DTO → domain, exact Int64 money, consistency checks
        │ APIClient (protocol)
Core/Networking  (DefaultAPIClient, Endpoint, APIError, APIConfiguration, DTO/*, Auth/*)
        │ HTTPTransport (protocol)
URLSessionTransport  (ephemeral, no cache/cookies, system trust only, no redirects)
```

The local store, vault and `AppStore` are not referenced anywhere above `Data/Remote`. Server data is held in memory by the view model and never written to local records.

## Money and wire types
`MinorString` is a base-10 string (`"9413000"`), validated against `^-?(0|[1-9][0-9]{0,13}|100000000000000)$`, converted to `Int64` paise. JSON numbers, decimals, exponents, signs other than `-`, leading zeros and values beyond ±10^14 are rejected. Basis points (`BpsValue`) arrive as strings and are accepted as strings or integers. Timestamps are UTC; dates (`APIDate`) are validated IST calendar dates. No `Double` touches a canonical amount.

## Environments and transport
| Environment | Base URL | Rules |
|---|---|---|
| local | `http://127.0.0.1:8787` | Debug builds only, loopback only. Release throws `environmentNotAllowed` |
| development | not configured | https only; `notConfigured` until a stack is approved |
| production | not configured | https only; `notConfigured` until a stack is approved |

ATS stays enabled with no exceptions in Release. Debug alone gets `NSAllowsLocalNetworking` from `Config/Debug-Info.plist` (set per configuration in `project.yml`). No pinning, no custom trust handling, no `NSAllowsArbitraryLoads` (`tools/check_boundaries.sh` fails on it).

## Authentication
`AuthenticationProvider` supplies credentials. Implemented: `NoAuthentication`; `BearerTokenAuthentication` (access token in the `Authorization` header only, header-injection-safe); `KeychainRefreshTokenStore` (this device only, after first unlock, nothing calls it yet); and the Debug-only `LocalIdentityAuthentication` (`x-local-identity: alice|bob`). That file is wrapped in `#if DEBUG`, and the boundary script fails if the header name appears anywhere else. The Cognito PKCE flow, token refresh with rotation and step-up sign-in are the next milestone's work and live behind the `TokenSource` protocol.

## Client behaviour
Typed `Endpoint<Response>`; arguments (dates, ids, currency, group-by) are validated before a request exists. Request timeout 15 s (health 5 s). Retries: GET only, at most 2, exponential backoff with jitter, for timeouts, connection loss, 502/503/504 and a short `Retry-After`. Never retried: 4xx, offline, cancellation. One refresh-and-retry after a 401. Responses over 2 MiB, non-JSON or wrong-shape bodies are rejected; unsupported `schemaVersion` is rejected. Server `message` text is never shown, only mapped `code`s. Cancelling the task cancels the request promptly.

## Supported endpoints
| Endpoint | Auth | Notes |
|---|---|---|
| `GET /health` | none | liveness |
| `GET /v1/me` | yes | sync state, capabilities, limits |
| `GET /v1/overview` | yes, sync enabled | partial-data flags and warnings preserved; unknown exposure stays `nil` |
| `GET /v1/audit/charges?from&to[&cardId&currency]` | yes, sync enabled | `from` and `to` mandatory |
| `GET /v1/cost-of-credit?[from&to&cardId]&groupBy` | yes, sync enabled | INR only; excluded currencies and unknown EMI principal reported |

## How to run
Backend: `cd backend && npm ci && npm run local` (alice: sync enabled; bob: no sync).
App: `cd ios && xcodegen generate`, run a Debug build, open Settings → Developer → Local backend. On a physical device use the Mac's address only over https; the Debug loopback rule doesn't reach another host.
Tests: `xcodebuild test -scheme MonLume -destination 'platform=iOS Simulator,name=iPhone 17 Pro'`. `LocalBackendIntegrationTests` run against the live server and skip when it isn't running.
Static check, no Xcode needed: `python3 scripts/check-wire-contract.py [--live http://127.0.0.1:8787]` compares the Swift DTO property names and nullability with real backend responses.

## Remaining differences from the backend contract
1. `IOS_INTEGRATION.md` says `*Bps` ratios are integers; the backend sends strings. The client accepts both. Backend doc fix suggested.
2. `IOS_INTEGRATION.md` calls the error extras `details`; the backend and OpenAPI use `issues`. The client reads `issues`.
3. `capabilities.sync` is true for every account (the feature exists); whether the user has opted in is `sync.state`. The client gates on `sync.state`.
4. The local mock's seeded data differs from the iOS golden fixtures, so numbers from the mock can't be compared with the on-device engine. The backend's golden test covers engine parity.
5. Server-side per-statement reconciliation (`GET /v1/reconciliation`), plan preview (501), statement push, corrections and evidence are not integrated here.
6. The backend contract was not changed.

## Not verified
Swift compilation and every Swift test; the XcodeGen folder reference for `contracts/api-examples` (tests fall back to the repository path); Debug plist merging; URLSession behaviour on a device; real TLS. Nothing was run against AWS or Cognito.
