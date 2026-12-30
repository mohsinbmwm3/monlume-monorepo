import { IDS, seedMutations } from '../src/local/seed.js';
import { harness, push } from './helpers.js';

/** Builds every documented example by running the real handlers against fictional seed data. */
export async function generateExamples(): Promise<Record<string, unknown>> {
  const h = harness();
  const seed = seedMutations();
  const sample = seed.slice(0, 2); // brief example: account + balance snapshot
  const pushRequest = { schemaVersion: 1, mutations: sample };
  const h2 = harness();
  const pushResponse = (await push(h2, sample)).body;
  const full = await push(h, seed);
  void full;
  const stale = { ...seed[1]!, mutationId: '99999999-0000-4000-8000-000000000001', baseVersion: 0 };
  const conflict = (await push(h, [stale])).body;
  return {
    'me.response.json': (await h.call({ path: '/v1/me' })).body,
    'push.request.json': pushRequest,
    'push.response.json': pushResponse,
    'push.conflict.response.json': conflict,
    'seed.push.request.json': { schemaVersion: 1, mutations: seed },
    'pull.response.json': (await h.call({ path: '/v1/sync/pull', query: { limit: '3' } })).body,
    'overview.response.json': (await h.call({ path: '/v1/overview' })).body,
    'charges-audit.response.json': (await h.call({ path: '/v1/audit/charges', query: { cardId: IDS.card, from: '2026-12-01', to: '2026-12-31' } })).body,
    'error.unauthenticated.response.json': (await h.call({ path: '/v1/me', sub: null })).body,
    'error.not-implemented.response.json': (await h.call({ method: 'POST', path: '/v1/plan/preview', body: {} })).body,
  };
}
