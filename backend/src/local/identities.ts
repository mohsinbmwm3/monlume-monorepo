import type { APIGatewayProxyEventV2 } from 'aws-lambda';
import { LOCAL_CLIENT_ID, LOCAL_ISSUER } from '../config/index.js';

/** Synthetic identities for local development and tests only. */
export const LOCAL_IDENTITIES = {
  alice: 'local-alice-0001',
  bob: 'local-bob-00001',
} as const;

/** `e2e-…` names are throwaway synthetic users, so every end-to-end run starts from its own empty account. */
const E2E_IDENTITY = /^e2e-[a-z0-9-]{4,40}$/;

export function localSubject(header: string): string | null {
  const who = header.toLowerCase();
  if (Object.hasOwn(LOCAL_IDENTITIES, who)) return LOCAL_IDENTITIES[who as keyof typeof LOCAL_IDENTITIES];
  return E2E_IDENTITY.test(who) ? `local-${who}` : null;
}

export interface FakeClaims {
  sub: string;
  iss?: string | undefined;
  client_id?: string | undefined;
  token_use?: string | undefined;
  scope?: string | undefined;
  exp?: number | undefined;
  auth_time?: number | undefined;
  iat?: number | undefined;
}

export function syntheticClaims(sub: string, now: Date, overrides: Partial<FakeClaims> = {}): Record<string, string> {
  const nowS = Math.floor(now.getTime() / 1000);
  const c: FakeClaims = {
    sub, iss: LOCAL_ISSUER, client_id: LOCAL_CLIENT_ID, token_use: 'access',
    scope: 'monlume/read monlume/write monlume/export monlume/account-delete', exp: nowS + 900, auth_time: nowS, ...overrides,
  };
  return Object.fromEntries(Object.entries(c).filter(([, v]) => v !== undefined).map(([k, v]) => [k, String(v)]));
}

export function buildEvent(opts: {
  method: string;
  path: string;
  claims?: Record<string, string> | null;
  body?: unknown;
  rawBody?: string;
  query?: Record<string, string>;
  headers?: Record<string, string>;
  requestId?: string;
}): APIGatewayProxyEventV2 {
  const body = opts.rawBody ?? (opts.body === undefined ? undefined : JSON.stringify(opts.body));
  return {
    version: '2.0',
    routeKey: `${opts.method} ${opts.path}`,
    rawPath: opts.path,
    rawQueryString: new URLSearchParams(opts.query ?? {}).toString(),
    headers: { ...(body !== undefined ? { 'content-type': 'application/json' } : {}), ...(opts.headers ?? {}) },
    queryStringParameters: opts.query,
    requestContext: {
      accountId: 'local', apiId: 'local', domainName: 'localhost', domainPrefix: 'local',
      http: { method: opts.method, path: opts.path, protocol: 'HTTP/1.1', sourceIp: '127.0.0.1', userAgent: 'local' },
      requestId: opts.requestId ?? 'local-req', routeKey: `${opts.method} ${opts.path}`, stage: 'local', time: '', timeEpoch: 0,
      ...(opts.claims ? { authorizer: { jwt: { claims: opts.claims, scopes: null } } } : {}),
    },
    body,
    isBase64Encoded: false,
  } as unknown as APIGatewayProxyEventV2;
}
