import { IDS, seedMutations } from '../src/local/seed.js';
import { harness, push } from './helpers.js';
import { InMemoryRepository } from '../src/repositories/memory.js';

/** Builds every documented example by running the real handlers against fictional seed data. */
export async function generateExamples(): Promise<Record<string, unknown>> {
  const seed = seedMutations();
  const sample = seed.slice(0, 2); // account + balance snapshot
  const h0 = harness(new InMemoryRepository());
  const pushResponse = (await push(h0, sample)).body;
  const me0 = (await h0.call({ path: '/v1/me' })).body;
  const h = harness(new InMemoryRepository());
  const notEnrolled = (await h.call({ path: '/v1/overview', noEnroll: true })).body;
  const consent = (await h.call({ method: 'PUT', path: '/v1/sync/consent', body: { state: 'enabled', consentVersion: 1 } })).body;
  await push(h, seed);
  const stale = { ...seed[1]!, mutationId: '99999999-0000-4000-8000-000000000001', baseVersion: 0 };
  const created = (await h.call({ method: 'POST', path: '/v1/account/export' })).body;
  return {
    'me.response.json': me0,
    'consent.request.json': { state: 'enabled', consentVersion: 1 },
    'consent.response.json': consent,
    'push.request.json': { schemaVersion: 1, mutations: sample },
    'push.response.json': pushResponse,
    'push.conflict.response.json': (await push(h, [stale])).body,
    'seed.push.request.json': { schemaVersion: 1, mutations: seed },
    'pull.response.json': (await h.call({ path: '/v1/sync/pull', query: { limit: '3' } })).body,
    'snapshot.response.json': (await h.call({ path: '/v1/sync/snapshot', query: { limit: '3' } })).body,
    'overview.response.json': (await h.call({ path: '/v1/overview' })).body,
    'charges-audit.response.json': (await h.call({ path: '/v1/audit/charges', query: { cardId: IDS.card, from: '2026-12-01', to: '2026-12-31' } })).body,
    'reconciliation.response.json': (await h.call({ path: '/v1/reconciliation' })).body,
    'cost-of-credit.response.json': (await h.call({ path: '/v1/cost-of-credit' })).body,
    'export.created.response.json': created,
    'export.page.response.json': (await h.call({ path: created.downloadPath, query: { limit: '2' } })).body,
    'error.unauthenticated.response.json': (await h.call({ path: '/v1/me', sub: null })).body,
    'error.sync-not-enabled.response.json': notEnrolled,
    'error.not-implemented.response.json': (await h.call({ method: 'POST', path: '/v1/plan/preview', body: {} })).body,
  };
}
