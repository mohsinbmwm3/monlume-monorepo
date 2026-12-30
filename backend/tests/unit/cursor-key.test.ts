import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { DescribeParametersCommand, PutParameterCommand, SSMClient } from '@aws-sdk/client-ssm';
import { GetCallerIdentityCommand, STSClient } from '@aws-sdk/client-sts';
import { mockClient } from 'aws-sdk-client-mock';
import { beforeEach, describe, expect, it } from 'vitest';

const dir = join(dirname(fileURLToPath(import.meta.url)), '..', '..', 'scripts', 'aws');
type Mod = {
  createCursorKey: (d: any) => Promise<{ status: string; reason?: string; version?: number }>;
  checkEnvironment: (env: Record<string, string | undefined>) => string | null;
  PARAMETER_NAME: string;
  EXPECTED_ARN: string;
};
const mod = (await import(/* @vite-ignore */ join(dir, 'create-cursor-key.mjs'))) as Mod;

const sts = new STSClient({ region: 'us-east-1' });
const ssm = new SSMClient({ region: 'us-east-1' });
const stsMock = mockClient(sts);
const ssmMock = mockClient(ssm);
const commands = { GetCallerIdentityCommand, DescribeParametersCommand, PutParameterCommand };
const ACCT = '845346050401';
const OTHER = '111122223333';
const iam = (acct: string, rest: string) => `arn:aws:iam::${acct}:${rest}`; // built, so this file holds no account ARN literal
const OK_IDENTITY = { Account: ACCT, Arn: iam(ACCT, 'user/monlume-developer'), UserId: 'AIDAEXAMPLE' };

function run(over: Record<string, unknown> = {}) {
  const lines: string[] = [];
  return { lines, promise: mod.createCursorKey({ sts, ssm, commands, log: (l: string) => lines.push(l), ...over }) };
}
const puts = () => ssmMock.commandCalls(PutParameterCommand);

beforeEach(() => {
  stsMock.reset();
  ssmMock.reset();
  stsMock.on(GetCallerIdentityCommand).resolves(OK_IDENTITY);
  ssmMock.on(DescribeParametersCommand).resolves({ Parameters: [] });
  ssmMock.on(PutParameterCommand).resolves({ Version: 1 });
});

describe('cursor key creation (mocked SDK)', () => {
  it('creates a SecureString with a random 32 byte base64 key and never overwrites', async () => {
    const r = run();
    const res = await r.promise;
    expect(res).toEqual({ status: 'created', version: 1 });
    expect(puts()).toHaveLength(1);
    const input = puts()[0]!.args[0].input;
    expect(input).toMatchObject({ Name: '/monlume/dev/cursor-signing-key', Type: 'SecureString', Overwrite: false });
    expect(Buffer.from(input.Value!, 'base64')).toHaveLength(32);
    expect(Buffer.from(input.Value!, 'base64').toString('base64')).toBe(input.Value);
    // metadata lookup uses an exact-name filter and happens before the write
    const d = ssmMock.commandCalls(DescribeParametersCommand)[0]!.args[0].input;
    expect(d.ParameterFilters).toEqual([{ Key: 'Name', Option: 'Equals', Values: ['/monlume/dev/cursor-signing-key'] }]);
    expect(ssmMock.calls().map((c) => c.args[0].constructor.name)).toEqual(['DescribeParametersCommand', 'PutParameterCommand']);
  });
  it('generates a different key each time, from the secure random source', async () => {
    await run().promise;
    await run().promise;
    const [a, b] = puts().map((c) => c.args[0].input.Value);
    expect(a).not.toBe(b);
    let asked = 0;
    await run({ random: (n: number) => { asked = n; return Buffer.alloc(n, 7); } }).promise;
    expect(asked).toBe(32);
  });
  it('never prints the key or the request, on success or failure', async () => {
    const outputs: string[] = [];
    const ok = run();
    await ok.promise;
    outputs.push(...ok.lines);
    const secret = puts()[0]!.args[0].input.Value!;
    ssmMock.reset();
    ssmMock.on(DescribeParametersCommand).resolves({ Parameters: [] });
    ssmMock.on(PutParameterCommand).rejects(Object.assign(new Error(`failed to store ${secret}`), { name: 'ThrottlingException' }));
    const bad = run({ random: () => Buffer.from(secret, 'base64') });
    const res = await bad.promise;
    outputs.push(...bad.lines, res.reason ?? '');
    for (const o of outputs) expect(o).not.toContain(secret);
    expect(res.status).toBe('failed');
    expect(res.reason).toContain('ThrottlingException');
    expect(res.reason).not.toContain('failed to store');
  });
  it('leaves an existing parameter untouched', async () => {
    ssmMock.reset();
    ssmMock.on(DescribeParametersCommand).resolves({ Parameters: [{ Name: '/monlume/dev/cursor-signing-key' }] });
    const r = run();
    expect((await r.promise).status).toBe('exists');
    expect(puts()).toHaveLength(0);
    expect(r.lines.join('\n')).toContain('not overwritten');
  });
  it('treats a concurrent creation (ParameterAlreadyExists) as existing, not as failure', async () => {
    ssmMock.reset();
    ssmMock.on(DescribeParametersCommand).resolves({ Parameters: [] });
    ssmMock.on(PutParameterCommand).rejects(Object.assign(new Error('exists'), { name: 'ParameterAlreadyExists' }));
    expect((await run().promise).status).toBe('exists');
    expect(puts()).toHaveLength(1);
    expect(puts()[0]!.args[0].input.Overwrite).toBe(false);
  });
  it.each([
    ['another account', { ...OK_IDENTITY, Account: OTHER, Arn: iam(OTHER, 'user/monlume-developer') }],
    ['another user', { ...OK_IDENTITY, Arn: iam(ACCT, 'user/someone-else') }],
    ['root', { ...OK_IDENTITY, Arn: iam(ACCT, 'root') }],
    ['an assumed role', { ...OK_IDENTITY, Arn: `arn:aws:sts::${ACCT}:assumed-role/Admin/session` }],
    ['a user with a suffix', { ...OK_IDENTITY, Arn: iam(ACCT, 'user/monlume-developer2') }],
    ['an empty identity', {}],
  ])('aborts before any SSM call for %s', async (_n, identity) => {
    stsMock.reset();
    stsMock.on(GetCallerIdentityCommand).resolves(identity);
    const res = await run().promise;
    expect(res.status).toBe('aborted');
    expect(ssmMock.calls()).toHaveLength(0);
  });
  it('aborts without touching SSM when identity cannot be verified', async () => {
    stsMock.reset();
    stsMock.on(GetCallerIdentityCommand).rejects(Object.assign(new Error('The security token included in the request is expired'), { name: 'ExpiredToken' }));
    const res = await run().promise;
    expect(res.status).toBe('aborted');
    expect(res.reason).toContain('ExpiredToken');
    expect(ssmMock.calls()).toHaveLength(0);
  });
  it.each(['AccessDeniedException', 'ThrottlingException', 'InternalServerError'])('a failing metadata lookup (%s) aborts and never creates', async (name) => {
    ssmMock.reset();
    ssmMock.on(DescribeParametersCommand).rejects(Object.assign(new Error('boom'), { name }));
    ssmMock.on(PutParameterCommand).resolves({ Version: 1 });
    const res = await run().promise;
    expect(res.status).toBe('aborted');
    expect(res.reason).toContain(name);
    expect(puts()).toHaveLength(0);
  });
  it('reports other create failures without retrying or overwriting', async () => {
    ssmMock.reset();
    ssmMock.on(DescribeParametersCommand).resolves({ Parameters: [] });
    ssmMock.on(PutParameterCommand).rejects(Object.assign(new Error('denied'), { name: 'AccessDeniedException', $metadata: { httpStatusCode: 400 } }));
    const res = await run().promise;
    expect(res).toMatchObject({ status: 'failed' });
    expect(res.reason).toContain('AccessDeniedException (HTTP 400)');
    expect(puts()).toHaveLength(1);
  });
});

describe('cursor key script environment isolation', () => {
  const base = { AWS_PROFILE: 'monlume-dev', AWS_REGION: 'us-east-1', AWS_CONFIG_FILE: '/Users/x/.aws-monlume/config', AWS_SHARED_CREDENTIALS_FILE: '/Users/x/.aws-monlume/credentials' };
  it('accepts the isolated environment', () => expect(mod.checkEnvironment(base)).toBeNull());
  it.each([
    [{ AWS_ACCESS_KEY_ID: 'x' }], [{ AWS_SESSION_TOKEN: 'x' }], [{ AWS_PROFILE: 'default' }], [{ AWS_REGION: 'ap-south-1' }],
    [{ AWS_CONFIG_FILE: '/Users/x/.aws/config' }], [{ AWS_SHARED_CREDENTIALS_FILE: '/Users/x/.aws/credentials' }],
    [{ MONLUME_EXPECTED_ACCOUNT: OTHER }], [{ MONLUME_EXPECTED_USER_ARN: iam(OTHER, 'user/x') }],
  ])('rejects %j', (over) => expect(mod.checkEnvironment({ ...base, ...over })).not.toBeNull());
});

describe('cursor key script source guardrails', () => {
  const src = readFileSync(join(dir, 'create-cursor-key.mjs'), 'utf8');
  const wrapper = readFileSync(join(dir, 'create-cursor-key.sh'), 'utf8');
  it('keeps the key in memory only', () => {
    expect(src).not.toMatch(/writeFile|appendFile|createWriteStream|child_process|execFile|spawn|process\.argv\[[2-9]\]|process\.env\.[A-Z_]*KEY|console\.(log|error|info|debug)\([^)]*(value|raw)\b/);
    expect(src).not.toMatch(/logger\s*:|ClientLogger|AWS_SDK_JS_LOG|middlewareStack/);
    expect(src).toContain("Overwrite: false");
    expect(src).toContain("'SecureString'");
  });
  it('the wrapper no longer uses the AWS CLI, stdin payloads or openssl for the key', () => {
    expect(wrapper).not.toMatch(/cli-input-json|\/dev\/stdin|openssl|put-parameter|printf/);
    expect(wrapper).toContain('create-cursor-key.mjs');
    expect(wrapper).toContain('require_identity');
  });
});
