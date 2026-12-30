import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parse } from 'yaml';
import { describe, expect, it } from 'vitest';
import { ROUTE_POLICIES } from '../../src/api/app.js';
import { SCOPE_ACCOUNT_DELETE, SCOPE_EXPORT, SCOPE_READ, SCOPE_WRITE } from '../../src/auth/context.js';
import { authorizationMatrix } from '../../scripts/authz-matrix.js';

const root = join(dirname(fileURLToPath(import.meta.url)), '..', '..');
const tpl = parse(readFileSync(join(root, 'template.yaml'), 'utf8'), { logLevel: 'error', customTags: ['!Ref', '!Sub', '!GetAtt', '!If', '!Equals'].map((tag) => ({ tag, resolve: (v: unknown) => v, identify: () => false })) }) as any;
const spec = parse(readFileSync(join(root, 'docs', 'openapi.yaml'), 'utf8')) as { paths: Record<string, Record<string, any>> };
const KNOWN_SCOPES = [SCOPE_READ, SCOPE_WRITE, SCOPE_EXPORT, SCOPE_ACCOUNT_DELETE];
const key = (m: string, p: string) => `${m} ${p}`;

/**
 * Route authorization inventory. Fails when a route has no explicit authorization policy, when the SAM template, the
 * OpenAPI contract and the code disagree, or when a sensitive operation loses its extra requirements.
 */
describe('route authorization inventory', () => {
  it('every route is public (health only) or carries exactly one known scope', () => {
    const open = ROUTE_POLICIES.filter((p) => p.scope === null).map((p) => key(p.method, p.path));
    expect(open).toEqual(['GET /health']);
    for (const p of ROUTE_POLICIES.filter((x) => x.scope !== null)) expect(KNOWN_SCOPES, key(p.method, p.path)).toContain(p.scope);
    expect(new Set(ROUTE_POLICIES.map((p) => key(p.method, p.path))).size).toBe(ROUTE_POLICIES.length);
  });

  it('template.yaml has exactly one event per route, with the same scope and the JWT authorizer', () => {
    const events = Object.values(tpl.Resources.ApiFunction.Properties.Events as Record<string, any>).map((e) => e.Properties);
    expect(events.map((e) => key(e.Method, e.Path)).sort()).toEqual(ROUTE_POLICIES.map((p) => key(p.method, p.path)).sort());
    for (const e of events) {
      const policy = ROUTE_POLICIES.find((p) => p.method === e.Method && p.path === e.Path)!;
      if (policy.scope === null) expect(e.Auth.Authorizer).toBe('NONE');
      else {
        expect(e.Auth.Authorizer, e.Path).toBe('CognitoJwt');
        expect(e.Auth.AuthorizationScopes, e.Path).toEqual([policy.scope]);
      }
    }
  });

  it('openapi.yaml documents every route with the same scope, and only those', () => {
    const documented: string[] = [];
    for (const [path, ops] of Object.entries(spec.paths)) {
      for (const [method, op] of Object.entries(ops)) {
        documented.push(key(method.toUpperCase(), path));
        const policy = ROUTE_POLICIES.find((p) => p.method === method.toUpperCase() && p.path === path);
        expect(policy, `${method} ${path} is not implemented`).toBeDefined();
        if (policy!.scope === null) expect(op.security).toEqual([]);
        else expect(op.security, `${method} ${path}`).toEqual([{ cognito: [policy!.scope] }]);
      }
    }
    expect(documented.sort()).toEqual(ROUTE_POLICIES.map((p) => key(p.method, p.path)).sort());
  });

  it('sensitive operations require a recent sign-in and their own scope; those scopes are not reused', () => {
    const find = (m: string, p: string) => ROUTE_POLICIES.find((x) => x.method === m && x.path === p)!;
    for (const [m, p] of [['POST', '/v1/account/export'], ['DELETE', '/v1/account'], ['DELETE', '/v1/sync/data']] as const) expect(find(m, p).recentAuth, key(m, p)).toBe(true);
    expect(ROUTE_POLICIES.filter((p) => p.scope === SCOPE_ACCOUNT_DELETE).map((p) => key(p.method, p.path))).toEqual(['DELETE /v1/account']);
    expect(ROUTE_POLICIES.filter((p) => p.scope === SCOPE_EXPORT).map((p) => p.path).sort()).toEqual(['/v1/account/export', '/v1/account/export/{exportId}']);
    expect(find('DELETE', '/v1/account').allowFrozen).toBe(true);
    expect(ROUTE_POLICIES.filter((p) => p.allowFrozen).length).toBe(1);
  });

  it('data-bearing routes require the sync opt-in', () => {
    for (const path of ['/v1/sync/push', '/v1/sync/pull', '/v1/sync/snapshot', '/v1/overview', '/v1/audit/charges', '/v1/reconciliation', '/v1/cost-of-credit']) {
      expect(ROUTE_POLICIES.find((p) => p.path === path)!.requiresSync, path).toBe(true);
    }
  });

  it('docs/AUTHORIZATION_MATRIX.md is up to date (run npm run gen:authz)', () => {
    expect(readFileSync(join(root, 'docs', 'AUTHORIZATION_MATRIX.md'), 'utf8')).toBe(authorizationMatrix());
  });
});
