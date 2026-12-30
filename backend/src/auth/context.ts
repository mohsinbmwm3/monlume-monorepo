import type { APIGatewayProxyEventV2 } from 'aws-lambda';
import { ApiError, Errors } from '../api/errors.js';
import type { AppConfig } from '../config/index.js';

export const SCOPE_READ = 'monlume/read';
export const SCOPE_WRITE = 'monlume/write';
/** Data export. Separate from write so a normal session never carries it. */
export const SCOPE_EXPORT = 'monlume/export';
/** Account deletion. Separate from write for the same reason. */
export const SCOPE_ACCOUNT_DELETE = 'monlume/account-delete';

const MAX_TOKEN_LIFETIME_SECONDS = 3600;
const CLOCK_SKEW_SECONDS = 60;

export interface AuthContext {
  /** Verified Cognito subject. The only source of tenant identity. */
  subject: string;
  scopes: ReadonlySet<string>;
  authTime: number | null;
}

const SUBJECT_PATTERN = /^[A-Za-z0-9-]{8,64}$/;

type Claims = Record<string, unknown>;

function claimsOf(event: APIGatewayProxyEventV2): Claims | null {
  const jwt = (event.requestContext as { authorizer?: { jwt?: { claims?: unknown } } }).authorizer?.jwt;
  const claims = jwt?.claims;
  return claims !== null && typeof claims === 'object' ? (claims as Claims) : null;
}

/**
 * Builds the auth context from trusted API Gateway JWT-authorizer output, failing closed on
 * anything missing or unexpected. API Gateway has verified signature/expiry; we still verify
 * issuer, client, token type, subject shape and scopes defensively (never trust a bare claim).
 * Identity never comes from the request body, path, query or headers.
 */
export function authContextFromEvent(event: APIGatewayProxyEventV2, config: AppConfig, now: Date): AuthContext {
  const claims = claimsOf(event);
  if (claims === null) throw Errors.unauthenticated();

  const sub = claims.sub;
  if (typeof sub !== 'string' || !SUBJECT_PATTERN.test(sub)) throw Errors.unauthenticated();
  if (claims.iss !== config.issuer) throw Errors.unauthenticated();
  if (claims.token_use !== 'access') throw Errors.unauthenticated(); // rejects ID tokens
  if (claims.client_id !== config.clientId) throw Errors.unauthenticated();

  const exp = Number(claims.exp);
  if (!Number.isFinite(exp) || exp * 1000 <= now.getTime()) throw Errors.unauthenticated();

  // Defensive: a misconfigured pool issuing long-lived tokens must not be silently accepted.
  if (claims.iat !== undefined) {
    const iat = Number(claims.iat);
    if (!Number.isFinite(iat) || exp - iat > MAX_TOKEN_LIFETIME_SECONDS || iat * 1000 > now.getTime() + CLOCK_SKEW_SECONDS * 1000) throw Errors.unauthenticated();
  }

  const rawScope = claims.scope;
  if (typeof rawScope !== 'string') throw Errors.unauthenticated();
  const scopes = new Set(rawScope.split(' ').filter(Boolean));

  const authTimeRaw = claims.auth_time;
  const authTime = authTimeRaw === undefined ? null : Number(authTimeRaw);
  if (authTime !== null && (!Number.isFinite(authTime) || authTime * 1000 > now.getTime() + CLOCK_SKEW_SECONDS * 1000)) throw Errors.unauthenticated();

  return { subject: sub, scopes, authTime };
}

/** Explicit per-route scope check (gateway scope matching is any-of, so we re-check). */
export function requireScope(ctx: AuthContext, scope: string): void {
  if (!ctx.scopes.has(scope)) throw new ApiError(403, 'INSUFFICIENT_SCOPE', 'Insufficient scope');
}

export function requireRecentAuth(ctx: AuthContext, now: Date, maxAgeSeconds: number): void {
  // auth_time is the time of the last interactive sign-in. It must not move on refresh; verify on AWS (docs/AUTHENTICATION.md).
  if (ctx.authTime === null || now.getTime() / 1000 - ctx.authTime > maxAgeSeconds) {
    throw new ApiError(403, 'REAUTH_REQUIRED', 'Recent re-authentication required');
  }
}
