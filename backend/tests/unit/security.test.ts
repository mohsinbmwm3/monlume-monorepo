import { describe, expect, it } from 'vitest';
import { ConfigError, assertLocalAuthAllowed, loadDeployedConfig } from '../../src/config/index.js';
import { decodeCursor, encodeCursor } from '../../src/security/cursor.js';
import { sanitizeLogEvent } from '../../src/security/logger.js';

const K = new Uint8Array(32).fill(1);

describe('cursor', () => {
  it('round-trips for the same tenant', () => {
    expect(decodeCursor(K, 'sub-a-0001', encodeCursor(K, 'sub-a-0001', 3, 42))).toEqual({ epoch: 3, revision: 42 });
  });
  it('rejects another tenant, tampering, wrong key and garbage', () => {
    const c = encodeCursor(K, 'sub-a-0001', 1, 42);
    expect(() => decodeCursor(K, 'sub-b-0001', c)).toThrow();
    const [body, tag] = c.split('.') as [string, string];
    const forged = Buffer.from(JSON.stringify({ v: 1, e: 1, r: 1 })).toString('base64url');
    expect(() => decodeCursor(K, 'sub-a-0001', `${forged}.${tag}`)).toThrow();
    expect(() => decodeCursor(new Uint8Array(32).fill(2), 'sub-a-0001', c)).toThrow();
    for (const g of ['', 'x', 'a.b.c', `${body}.`, '.'.repeat(3), 'e30.AAAA', 'x'.repeat(500)]) expect(() => decodeCursor(K, 'sub-a-0001', g)).toThrow();
  });
});

describe('logger redaction', () => {
  it('drops everything outside the allowlist and sanitizes values', () => {
    const out = sanitizeLogEvent({
      requestId: 'r1', route: 'GET /v1/me', status: 200, resultClass: '2xx', durationMs: 3,
      // @ts-expect-error deliberately smuggle disallowed fields
      body: '{"balanceMinor":"123"}', authorization: 'Bearer secret', token: 'abc',
    });
    expect(Object.keys(out).sort()).toEqual(['durationMs', 'requestId', 'resultClass', 'route', 'status']);
    expect(JSON.stringify(out)).not.toMatch(/secret|balance|abc/);
  });
  it('neutralises injection characters in allowed strings', () => {
    expect(sanitizeLogEvent({ requestId: 'a"\n{b}', route: 'x', status: 1, resultClass: '2xx', durationMs: 1 }).requestId).toBe('a__{b}'.replace('{b}', '_b_'));
  });
});

describe('local-auth production guard', () => {
  it.each([
    [{ AWS_LAMBDA_FUNCTION_NAME: 'fn' }],
    [{ AWS_EXECUTION_ENV: 'AWS_Lambda_nodejs24.x' }],
    [{ NODE_ENV: 'production' }],
    [{ MONLUME_STAGE: 'dev' }],
    [{ MONLUME_STAGE: 'prod' }],
  ])('refuses in %j', (env) => {
    expect(() => assertLocalAuthAllowed(env)).toThrow(ConfigError);
  });
  it('allows a plain local environment', () => {
    expect(() => assertLocalAuthAllowed({})).not.toThrow();
    expect(() => assertLocalAuthAllowed({ MONLUME_STAGE: 'local' })).not.toThrow();
  });
  it('deployed config refuses a local-auth flag, missing issuer/client, bad stage and weak key', () => {
    const ok = { COGNITO_ISSUER: 'https://cognito-idp.example/pool', COGNITO_APP_CLIENT_ID: 'c', MONLUME_STAGE: 'dev' };
    const key = new Uint8Array(32);
    expect(loadDeployedConfig(ok, key).localAuth).toBe(false);
    expect(() => loadDeployedConfig({ ...ok, MONLUME_LOCAL_AUTH: '1' }, key)).toThrow(ConfigError);
    expect(() => loadDeployedConfig({ ...ok, COGNITO_ISSUER: undefined }, key)).toThrow(ConfigError);
    expect(() => loadDeployedConfig({ ...ok, COGNITO_ISSUER: 'http://x' }, key)).toThrow(ConfigError);
    expect(() => loadDeployedConfig({ ...ok, MONLUME_STAGE: 'local' }, key)).toThrow(ConfigError);
    expect(() => loadDeployedConfig(ok, new Uint8Array(8))).toThrow(ConfigError);
  });
});
