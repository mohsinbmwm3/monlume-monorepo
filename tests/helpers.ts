import { randomUUID } from 'node:crypto';
import { createApp } from '../src/api/app.js';
import { DEFAULT_LIMITS, LOCAL_CLIENT_ID, LOCAL_ISSUER, type AppConfig } from '../src/config/index.js';
import { buildEvent, syntheticClaims, type FakeClaims } from '../src/local/identities.js';
import { InMemoryRateLimiter, InMemoryRepository } from '../src/repositories/memory.js';
import type { Repository } from '../src/repositories/types.js';
import { createLogger } from '../src/security/logger.js';

export const FIXED_NOW = new Date('2026-12-30T12:00:00Z');
export const KEY = new Uint8Array(32).fill(7); // test-only synthetic key
export const ALICE = 'test-alice-0001';
export const BOB = 'test-bob-000001';

export interface Harness {
  repo: Repository;
  logs: string[];
  clock: { now: Date };
  config: AppConfig;
  call: (o: CallOpts) => Promise<{ status: number; body: any; headers: Record<string, any>; raw: string }>;
}
export interface CallOpts {
  method?: string;
  path: string;
  sub?: string | null;
  claims?: Partial<FakeClaims>;
  rawClaims?: Record<string, string> | null;
  body?: unknown;
  rawBody?: string;
  query?: Record<string, string>;
  headers?: Record<string, string>;
}

export function harness(repo: Repository = new InMemoryRepository(), limits: Partial<AppConfig['limits']> = {}): Harness {
  const clock = { now: new Date(FIXED_NOW) };
  const logs: string[] = [];
  const config: AppConfig = {
    stage: 'local', issuer: LOCAL_ISSUER, clientId: LOCAL_CLIENT_ID, localAuth: true, cursorKey: KEY,
    limits: { ...DEFAULT_LIMITS, ...limits }, reauthMaxAgeSeconds: 300,
  };
  const app = createApp({ config, repo, limiter: new InMemoryRateLimiter(), logger: createLogger((l) => logs.push(l)), now: () => clock.now });
  return {
    repo, logs, clock, config,
    async call(o) {
      const claims = o.rawClaims !== undefined ? o.rawClaims : o.sub === null ? null : syntheticClaims(o.sub ?? ALICE, clock.now, o.claims);
      const res = await app(buildEvent({
        method: o.method ?? 'GET', path: o.path, claims,
        ...(o.body !== undefined ? { body: o.body } : {}), ...(o.rawBody !== undefined ? { rawBody: o.rawBody } : {}),
        ...(o.query ? { query: o.query } : {}), ...(o.headers ? { headers: o.headers } : {}),
      }));
      return { status: res.statusCode ?? 0, body: res.body ? JSON.parse(res.body) : undefined, headers: res.headers ?? {}, raw: res.body ?? '' };
    },
  };
}

export const uuid = () => randomUUID();

export function upsert(kind: string, recordId: string, data: Record<string, unknown>, baseVersion = 0, mutationId = randomUUID()) {
  return { mutationId, kind, recordId, baseVersion, operation: 'upsert', data };
}
export const del = (kind: string, recordId: string, baseVersion: number, mutationId = randomUUID()) => ({ mutationId, kind, recordId, baseVersion, operation: 'delete' });

export const acct = (over: Record<string, unknown> = {}) => ({ institutionName: 'Demo Bank', displayName: 'Everyday', currency: 'INR', accountType: 'savings', ...over });

export async function push(h: Harness, mutations: unknown[], sub: string = ALICE) {
  return h.call({ method: 'POST', path: '/v1/sync/push', sub, body: { schemaVersion: 1, mutations } });
}
