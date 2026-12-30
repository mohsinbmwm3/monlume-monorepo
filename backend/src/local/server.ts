/**
 * LOCAL-ONLY mock/dev server. Binds to 127.0.0.1, uses synthetic identities, in-memory storage
 * and fictional seed data. Refuses to start in AWS or production-like environments.
 * Usage: npm run local ; then send header `x-local-identity: alice` (or `bob`).
 */
import { createServer } from 'node:http';
import { randomBytes } from 'node:crypto';
import { createApp } from '../api/app.js';
import { DEFAULT_LIMITS, LOCAL_CLIENT_ID, LOCAL_ISSUER, assertLocalAuthAllowed } from '../config/index.js';
import { InMemoryRateLimiter, InMemoryRepository } from '../repositories/memory.js';
import { createLogger } from '../security/logger.js';
import { LOCAL_IDENTITIES, buildEvent, localSubject, syntheticClaims } from './identities.js';
import { seedMutations } from './seed.js';
import { runPurgeCycle } from '../sync/lifecycle.js';

assertLocalAuthAllowed(process.env);

const port = Number(process.env.MONLUME_LOCAL_PORT ?? 8787);
/** Lets end-to-end tests run the purge worker on demand. Off unless asked for; this server is loopback-only either way. */
const testControls = process.env.MONLUME_LOCAL_TEST_CONTROLS === '1';
const now = () => new Date();
const repo = new InMemoryRepository();
const app = createApp({
  config: {
    stage: 'local', issuer: LOCAL_ISSUER, clientId: LOCAL_CLIENT_ID, localAuth: true,
    cursorKey: randomBytes(32), limits: { ...DEFAULT_LIMITS, requestsPerMinutePerSubject: 100_000 }, reauthMaxAgeSeconds: 300,
  },
  repo, limiter: new InMemoryRateLimiter(), logger: createLogger((l) => console.log(l)), now,
});

async function seed(): Promise<void> {
  const sub = LOCAL_IDENTITIES.alice;
  // Sync is opt-in: alice has consented; bob has an account but has not enabled sync.
  const consent = await app(buildEvent({ method: 'PUT', path: '/v1/sync/consent', claims: syntheticClaims(sub, now()), body: { state: 'enabled', consentVersion: 1 } }));
  if (consent.statusCode !== 200) throw new Error('consent seed failed');
  const res = await app(buildEvent({ method: 'POST', path: '/v1/sync/push', claims: syntheticClaims(sub, now()), body: { schemaVersion: 1, mutations: seedMutations() } }));
  if (res.statusCode !== 200) throw new Error('seed failed');
}

const server = createServer((req, res) => {
  const chunks: Buffer[] = [];
  let size = 0;
  req.on('data', (c: Buffer) => {
    size += c.length;
    if (size <= 1024 * 1024) chunks.push(c);
  });
  req.on('end', () => {
    void (async () => {
      const url = new URL(req.url ?? '/', 'http://localhost');
      if (testControls && req.method === 'POST' && url.pathname === '/__local/purge') {
        const summary = await runPurgeCycle(repo, now());
        res.writeHead(200, { 'content-type': 'application/json' });
        res.end(JSON.stringify(summary));
        return;
      }
      const sub = localSubject(String(req.headers['x-local-identity'] ?? ''));
      const scopes = req.headers['x-local-scopes'];
      const authTime = req.headers['x-local-auth-age'];
      const claims = sub
        ? syntheticClaims(sub, now(), {
            ...(typeof scopes === 'string' ? { scope: scopes } : {}),
            ...(typeof authTime === 'string' ? { auth_time: Math.floor(now().getTime() / 1000) - Number(authTime) } : {}),
          })
        : null;
      const headers: Record<string, string> = {};
      for (const [k, v] of Object.entries(req.headers)) if (typeof v === 'string') headers[k] = v;
      const rawBody = size > 0 ? Buffer.concat(chunks).toString('utf8') : undefined;
      const event = buildEvent({
        method: req.method ?? 'GET', path: url.pathname, claims, headers,
        ...(rawBody !== undefined ? { rawBody } : {}), query: Object.fromEntries(url.searchParams),
      });
      const out = await app(event);
      res.writeHead(out.statusCode ?? 500, out.headers as Record<string, string>);
      res.end(out.body ?? '');
    })();
  });
});

await seed();
server.listen(port, '127.0.0.1', () => {
  console.log(`MonLume LOCAL mock API on http://127.0.0.1:${port}  (synthetic data, in-memory, local auth)`);
  console.log('Use header  x-local-identity: alice  (sync enabled, seeded)  or  bob  (account, sync NOT enabled)');
});
