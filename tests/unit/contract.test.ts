import { readFileSync, readdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import SwaggerParser from '@apidevtools/swagger-parser';
import { Ajv2020 } from 'ajv/dist/2020.js';
import addFormatsModule from 'ajv-formats';
import { parse } from 'yaml';
import { describe, expect, it } from 'vitest';
import { IDS, seedMutations } from '../../src/local/seed.js';
import { generateExamples } from '../examples.js';
import { harness, push, upsert, uuid } from '../helpers.js';

const root = join(dirname(fileURLToPath(import.meta.url)), '..', '..');
const specPath = join(root, 'docs', 'openapi.yaml');
const spec = parse(readFileSync(specPath, 'utf8')) as { paths: Record<string, Record<string, any>>; components: { schemas: Record<string, unknown> } };

const ajv = new Ajv2020({ strict: false, allErrors: true });
// CJS/ESM interop: the callable is the default export.
type AddFormats = (a: Ajv2020) => unknown;
const mod = addFormatsModule as unknown as { default?: AddFormats } & AddFormats;
(mod.default ?? mod)(ajv);
// One document so internal "#/components/schemas/X" refs resolve naturally.
ajv.addSchema({ $id: 'https://monlume.invalid/openapi', components: spec.components });
const validator = (name: string) => {
  const v = ajv.getSchema(`https://monlume.invalid/openapi#/components/schemas/${name}`);
  if (!v) throw new Error(`schema ${name} missing`);
  return v;
};
const expectValid = (name: string, data: unknown) => {
  const v = validator(name);
  expect(v(data), JSON.stringify(v.errors?.slice(0, 3))).toBe(true);
};

describe('OpenAPI document', () => {
  it('is a valid OpenAPI 3.1 document (swagger-parser validate)', async () => {
    const api = await SwaggerParser.validate(specPath);
    expect((api as { openapi: string }).openapi).toBe('3.1.0');
  });
  it('declares exactly the implemented routes, and only /health is public', () => {
    const ops = Object.entries(spec.paths).flatMap(([p, m]) => Object.entries(m).map(([method, o]) => ({ key: `${method.toUpperCase()} ${p}`, o })));
    expect(ops.map((o) => o.key).sort()).toEqual([
      'DELETE /v1/account', 'GET /health', 'GET /v1/audit/charges', 'GET /v1/me', 'GET /v1/overview', 'GET /v1/sync/pull',
      'POST /v1/account/export', 'POST /v1/plan/preview', 'POST /v1/sync/push',
    ]);
    const open = ops.filter((o) => Array.isArray(o.o.security) && o.o.security.length === 0).map((o) => o.key);
    expect(open).toEqual(['GET /health']);
  });
  it('documented scopes match the template and the code', () => {
    const tpl = readFileSync(join(root, 'template.yaml'), 'utf8');
    const expected: Record<string, string> = { '/v1/sync/push': 'write', '/v1/account/export': 'write', '/v1/me': 'read', '/v1/sync/pull': 'read', '/v1/overview': 'read', '/v1/audit/charges': 'read', '/v1/plan/preview': 'read' };
    for (const [path, scope] of Object.entries(expected)) {
      const op = Object.values(spec.paths[path]!)[0];
      expect(op.security[0].cognito).toEqual([`monlume/${scope}`]);
      expect(tpl).toMatch(new RegExp(`Path: ${path.replace(/\//g, '\\/')}, Auth: \\{ Authorizer: CognitoJwt, AuthorizationScopes: \\[monlume/${scope}\\]`));
    }
  });
});

describe('real responses conform to the contract', () => {
  it('validates every real response against its documented schema', async () => {
    const h = harness();
    expectValid('Health', (await h.call({ path: '/health', sub: null })).body);
    expectValid('Me', (await h.call({ path: '/v1/me' })).body);
    const req = { schemaVersion: 1, mutations: seedMutations() };
    expectValid('PushRequest', req);
    const pushed = (await push(h, seedMutations())).body;
    expectValid('PushResponse', pushed);
    expectValid('PushResponse', (await push(h, seedMutations())).body); // duplicates
    const conflict = (await push(h, [upsert('goal', IDS.goal, { name: 'x', currency: 'INR', targetMinor: '1' }, 0)])).body;
    expect(conflict.results[0].status).toBe('conflict');
    expectValid('PushResponse', conflict);
    expectValid('PullResponse', (await h.call({ path: '/v1/sync/pull', query: { limit: '5' } })).body);
    expectValid('Overview', (await h.call({ path: '/v1/overview' })).body);
    expectValid('ChargesAudit', (await h.call({ path: '/v1/audit/charges', query: { from: '2026-12-01', to: '2026-12-31', cardId: IDS.card } })).body);
    expectValid('ErrorResponse', (await h.call({ path: '/v1/me', sub: null })).body);
    expectValid('ErrorResponse', (await h.call({ method: 'POST', path: '/v1/plan/preview', body: {} })).body);
    expectValid('ErrorResponse', (await h.call({ path: '/v1/sync/pull', query: { cursor: 'x' } })).body);
    expectValid('DeleteAccountResponse', (await h.call({ method: 'DELETE', path: '/v1/account' })).body);
  });
  it('the request schema rejects what the server rejects (float amounts, unknown kinds, >25 mutations)', () => {
    const m = seedMutations()[1]!;
    const withData = (d: object) => ({ schemaVersion: 1, mutations: [{ ...m, data: { ...(m.data as object), ...d } }] });
    expect(validator('PushRequest')(withData({ balanceMinor: '285.50' }))).toBe(false);
    expect(validator('PushRequest')(withData({ balanceMinor: 100 }))).toBe(false);
    expect(validator('PushRequest')(withData({ extra: 1 }))).toBe(false);
    expect(validator('PushRequest')({ schemaVersion: 1, mutations: [{ ...m, kind: 'nope' }] })).toBe(false);
    expect(validator('PushRequest')({ schemaVersion: 1, mutations: Array(26).fill(m) })).toBe(false);
    void uuid;
  });
});

describe('checked-in examples', () => {
  it('docs/examples are exactly what the code produces today (no drift) and validate', async () => {
    const generated = await generateExamples();
    const dir = join(root, 'docs', 'examples');
    expect(readdirSync(dir).sort()).toEqual(Object.keys(generated).sort());
    for (const [name, value] of Object.entries(generated)) {
      expect(JSON.parse(readFileSync(join(dir, name), 'utf8')), name).toEqual(value);
    }
    expectValid('Me', generated['me.response.json']);
    expectValid('PushRequest', generated['push.request.json']);
    expectValid('PushRequest', generated['seed.push.request.json']);
    expectValid('PushResponse', generated['push.response.json']);
    expectValid('PullResponse', generated['pull.response.json']);
    expectValid('Overview', generated['overview.response.json']);
    expectValid('ChargesAudit', generated['charges-audit.response.json']);
  });
  it('contain no real-looking identity or secret material', () => {
    const dir = join(root, 'docs', 'examples');
    for (const f of readdirSync(dir)) {
      const t = readFileSync(join(dir, f), 'utf8');
      expect(t, f).not.toMatch(/eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}|@[a-z0-9-]+\.(com|in|org)|AKIA[0-9A-Z]{16}/);
    }
  });
});
