# Authentication and token lifecycle

Status labels used across the docs: **Verified locally** (code and tests, no AWS), **Awaiting AWS** (implemented, needs a deployed stack), **Partial**, **Not implemented**, **Release blocker**. The per-control register is in `SECURITY_REVIEW.md`.

## Design

- Identity provider: Amazon Cognito user pool. The backend never issues, signs or stores tokens and has no password handling.
- Flow: OAuth 2.0 authorization code with PKCE (S256) through the Cognito hosted UI, from a public client with no secret (`ASWebAuthenticationSession`). Callback `monlume://auth/callback` (provisional). No implicit flow, no password or SRP flow on the client (`ExplicitAuthFlows` is empty: Cognito documents refresh token rotation as incompatible with `ALLOW_REFRESH_TOKEN_AUTH`; refresh uses the OAuth token endpoint).
- The app sends the **access** token as `Authorization: Bearer`. ID tokens are rejected.
- Google and Apple federation are deferred.
- Sign-up is invite-only in dev (`AllowAdminCreateUserOnly`); test users are created by the owner.
- Requested scopes: `openid` plus the `monlume/*` scopes.

## Two checks on every request

| Layer | Checks | Status |
| --- | --- | --- |
| API Gateway JWT authorizer (per route) | Signature (JWKS), issuer, expiry, audience (matched to the access token's `client_id`), required scope | Awaiting AWS |
| Handler (`src/auth/context.ts`) | Trusted authorizer context present; issuer; `client_id`; `token_use=access`; `exp`; lifetime of at most one hour when `iat` is present; `iat` and `auth_time` not in the future; subject shape; scope claim; the route's own scope; recent sign-in where required | Verified locally |

Cognito access tokens carry no `aud` claim; API Gateway's audience check compares against `client_id`, and the handler checks `client_id` again. The handler does not verify signatures. That is the gateway's job and cannot be tested locally. `tests/aws/auth.aws.test.ts` contains the checks to run against a deployed dev stack (tampered signature, swapped payload, ID token, expired token, missing scope, no-store headers).

Identity is only the verified `sub`. It is never read from headers, query or body.

## Scopes

| Scope | Grants |
| --- | --- |
| `monlume/read` | Read own data, derived views, sync pull and snapshot |
| `monlume/write` | Push, sync consent, cloud wipe |
| `monlume/export` | Create and download an export |
| `monlume/account-delete` | Delete the account |

Full per-route list: `AUTHORIZATION_MATRIX.md` (generated). Gateway scope matching is any-of; the handler re-checks the single required scope.

## Token lifetimes

| Token | Lifetime | Where |
| --- | --- | --- |
| Access | 10 minutes | `template.yaml` (Cognito minimum is 5) |
| ID | 10 minutes | Not used by the API |
| Refresh | 30 days, rotated on use (10 second retry grace) | `RefreshTokenRotation` enabled (needs the Essentials tier); revocation enabled |

## Recent authentication (step-up)

Account deletion, export and cloud wipe need `auth_time` within 5 minutes. `auth_time` is the time of the last interactive sign-in; a refresh must not advance it. A token without `auth_time`, with a stale one, or with one in the future is rejected (403 `REAUTH_REQUIRED`, or 401 for the future case). Verified locally with synthetic claims; Cognito's `auth_time` behaviour after refresh is **Awaiting AWS** and is a release blocker to confirm.

Export and deletion scopes are meant to live only in a short step-up session:

1. Normal sign-in requests `monlume/read monlume/write`. Refreshes can only return those scopes.
2. For export or deletion, the app starts a new interactive authorization request for `monlume/export` or `monlume/account-delete` that forces a fresh sign-in (`prompt=login` or `max_age=0` if the pool supports it; otherwise end the hosted UI session first).
3. The app makes the one call, then discards that session and revokes its refresh token.

Awaiting AWS: confirm the pool honours a scope subset per request and the forced re-login.

## Logout, expiry, revocation and disabled accounts

| Event | Guarantee |
| --- | --- |
| User signs out in the app | App deletes tokens from Keychain and calls the Cognito revoke endpoint. Local data stays. |
| Access token expires | Rejected by the gateway and handler (401). Client refreshes once, retries once. |
| Refresh token revoked or rotated away | Refresh fails (`invalid_grant`); the app returns to signed-out and keeps local data. |
| Access token after revocation or user disable | **Still accepted until it expires (at most 10 minutes).** The gateway JWT authorizer is stateless and does not consult revocation. Sensitive operations also need a fresh sign-in, which a disabled user cannot complete. |
| Account deletion requested | Immediate: every route except `DELETE /v1/account` returns 403 `ACCOUNT_FROZEN`, even with a valid token. Verified locally. |
| Account purged | A minimal `deleted` marker remains; every route returns 403 `ACCOUNT_DELETED`, and consent, push and sync cannot recreate data. Verified locally. |
| Deleting the Cognito user | Not done by the backend today. To delete the identity too, an operator step or a later feature is needed. **Partial.** |

## What is not done

- No custom authentication server, token issuance, or development shortcut in deployable code. The local synthetic identities live in `src/local/` and are excluded from the Lambda bundle (bundle check and template test).
- MFA is optional in the pool. Enforcement is an owner decision.
- Cognito advanced security features (paid) are not enabled.
