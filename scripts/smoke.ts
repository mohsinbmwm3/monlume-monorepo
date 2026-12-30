/** Smoke test against the LOCAL mock server (npm run local). Synthetic data only. */
const base = process.env.MONLUME_BASE_URL ?? 'http://127.0.0.1:8787';
const h = { 'x-local-identity': 'alice' };

async function get(path: string, headers: Record<string, string> = h) {
  const r = await fetch(`${base}${path}`, { headers });
  return { status: r.status, body: (await r.json()) as Record<string, any> };
}
const check = (name: string, ok: boolean) => {
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${name}`);
  if (!ok) process.exitCode = 1;
};

check('health is public', (await get('/health', {})).status === 200);
check('me requires auth', (await get('/v1/me', {})).status === 401);
const me = await get('/v1/me');
check('me works for alice', me.status === 200 && me.body.user.status === 'active');
const ov = await get('/v1/overview');
check('overview has seeded cash', ov.body.cash.totalMinor === '28500000');
check('bob sees none of alice data', (await get('/v1/overview', { 'x-local-identity': 'bob' })).body.cash.totalMinor === '0');
const pull = await get('/v1/sync/pull?limit=5');
check('pull returns ordered changes', pull.body.changes.length === 5 && pull.body.hasMore === true);
