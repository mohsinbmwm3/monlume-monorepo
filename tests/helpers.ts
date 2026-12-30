import { randomUUID } from 'node:crypto';
import { createApp } from '../src/api/app.js';
import { DEFAULT_LIMITS, LOCAL_CLIENT_ID, LOCAL_ISSUER, type AppConfig } from '../src/config/index.js';
import { buildEvent, syntheticClaims, type FakeClaims } from '../src/local/identities.js';
import { InMemoryRateLimiter, InMemoryRepository } from '../src/repositories/memory.js';
import type { Repository } from '../src/repositories/types.js';
import { createLogger } from '../src/security/logger.js';
import { testRepository } from './ddb/setup.js';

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
  /** Opt in to cloud sync for a subject (what the app does after the user agrees). */
  enroll: (sub?: string) => Promise<void>;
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
  /** Do not auto-enrol the subject in cloud sync before this call. */
  noEnroll?: boolean;
}

const SYNC_PATHS = ['/v1/sync/push', '/v1/sync/pull', '/v1/overview', '/v1/audit/charges', '/v1/reconciliation', '/v1/cost-of-credit'];
let prefixSeq = 0;

/** Wraps a shared repository so each harness gets its own tenants (used when running the suite against DynamoDB). */
function isolate(repo: Repository, prefix: string): Repository {
  const p = (s: string) => `${prefix}-${s}`;
  const wrap = new Proxy(repo, {
    get(target, prop, receiver) {
      const v = Reflect.get(target, prop, receiver) as unknown;
      if (typeof v !== 'function') return v;
      if (prop === 'listDuePurges') return async (now: string, limit: number) => (await (v as (...a: unknown[]) => unknown).call(target, now, limit) as string[]).filter((s) => s.startsWith(`${prefix}-`)).map((s) => s.slice(prefix.length + 1));
      if (prop === 'createMeta' || typeof prop === 'string') {
        return (subject: string, ...rest: unknown[]) => (v as (...a: unknown[]) => unknown).call(target, typeof subject === 'string' ? p(subject) : subject, ...rest);
      }
      return v;
    },
  });
  return wrap as Repository;
}

export function harness(repo?: Repository, limits: Partial<AppConfig['limits']> = {}, opts: { stage?: AppConfig['stage'] } = {}): Harness {
  const real = repo ?? testRepository() ?? new InMemoryRepository();
  const useRepo = repo ? repo : real instanceof InMemoryRepository ? real : isolate(real, `r${Date.now().toString(36)}${prefixSeq++}`);
  const clock = { now: new Date(FIXED_NOW) };
  const logs: string[] = [];
  const config: AppConfig = {
    stage: opts.stage ?? 'local', issuer: LOCAL_ISSUER, clientId: LOCAL_CLIENT_ID, localAuth: true, cursorKey: KEY,
    limits: { ...DEFAULT_LIMITS, ...limits }, reauthMaxAgeSeconds: 300,
  };
  let n = 0;
  const app = createApp({ config, repo: useRepo, limiter: new InMemoryRateLimiter(), logger: createLogger((l) => logs.push(l)), now: () => clock.now, newId: () => `exp-${(++n).toString().padStart(4, '0')}` });
  const enrolled = new Set<string>();
  const raw = async (o: CallOpts) => {
    const claims = o.rawClaims !== undefined ? o.rawClaims : o.sub === null ? null : syntheticClaims(o.sub ?? ALICE, clock.now, o.claims);
    const res = await app(buildEvent({
      method: o.method ?? 'GET', path: o.path, claims,
      ...(o.body !== undefined ? { body: o.body } : {}), ...(o.rawBody !== undefined ? { rawBody: o.rawBody } : {}),
      ...(o.query ? { query: o.query } : {}), ...(o.headers ? { headers: o.headers } : {}),
    }));
    return { status: res.statusCode ?? 0, body: res.body ? JSON.parse(res.body) : undefined, headers: res.headers ?? {}, raw: res.body ?? '' };
  };
  const enroll = async (sub: string = ALICE) => {
    const r = await raw({ method: 'PUT', path: '/v1/sync/consent', sub, body: { state: 'enabled', consentVersion: 1 } });
    if (r.status !== 200) { let why = ''; try { await (useRepo as any).setConsent(sub, 'enabled', 1, new Date(FIXED_NOW).toISOString()); } catch (e) { why = `${(e as Error).name}: ${(e as Error).message}`; } throw new Error(`enroll failed ${r.status} ${why}`); }
    enrolled.add(sub);
  };
  return {
    repo: useRepo, logs, clock, config, enroll,
    async call(o) {
      const sub = o.sub === undefined ? ALICE : o.sub;
      if (sub !== null && o.rawClaims === undefined && o.noEnroll !== true && !enrolled.has(sub) && SYNC_PATHS.includes(o.path)) await enroll(sub);
      return raw(o);
    },
  };
}

export const uuid = () => randomUUID();
const idn = (() => { let i = 0; return () => `rec-${(++i).toString().padStart(6, '0')}`; })();
/** Opaque record id (iOS-style string). */
export const rid = (prefix = 'rec') => `${prefix}-${idn().slice(4)}`;

export function upsert(kind: string, recordId: string, data: Record<string, unknown>, baseVersion = 0, mutationId = randomUUID()) {
  return { mutationId, kind, recordId, baseVersion, operation: 'upsert', data };
}
export const del = (kind: string, recordId: string, baseVersion: number, mutationId = randomUUID()) => ({ mutationId, kind, recordId, baseVersion, operation: 'delete' });

export const acct = (over: Record<string, unknown> = {}) => ({ institutionName: 'Demo Bank', displayName: 'Everyday', currency: 'INR', accountType: 'savings', ...over });
export const goal = (title = 'g', over: Record<string, unknown> = {}) => ({ title, currency: 'INR', targetMinor: '1', ...over });
export const card = (over: Record<string, unknown> = {}) => ({ name: 'Demo Card', currency: 'INR', ...over });

export async function push(h: Harness, mutations: unknown[], sub: string = ALICE) {
  return h.call({ method: 'POST', path: '/v1/sync/push', sub, body: { schemaVersion: 1, mutations } });
}
