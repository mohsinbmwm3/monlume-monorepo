import { spawnSync } from 'node:child_process';
import { mkdtempSync, mkdirSync, readFileSync, readdirSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parse } from 'yaml';
import { describe, expect, it } from 'vitest';

const root = join(dirname(fileURLToPath(import.meta.url)), '..', '..');
const read = (p: string) => readFileSync(join(root, p), 'utf8');

// ---------------------------------------------------------------- CloudFormation helpers
const ACCOUNT = '845346050401';
const REGION = 'us-east-1';
const STACK = 'monlume-dev';
const BUCKET_ARN = `arn:aws:s3:::${STACK}-artifacts-${ACCOUNT}-${REGION}`;
const EXEC_ROLE = `arn:aws:iam::${ACCOUNT}:role/${STACK}-cfn-exec`;
const BOUNDARY = `arn:aws:iam::${ACCOUNT}:policy/${STACK}-lambda-boundary`;
const API_ROLE = `arn:aws:iam::${ACCOUNT}:role/${STACK}-api-role`;
const PURGE_ROLE = `arn:aws:iam::${ACCOUNT}:role/${STACK}-purge-role`;
const DEV_USER = `arn:aws:iam::${ACCOUNT}:user/monlume-developer`;

const subVars: Record<string, string> = {
  'AWS::AccountId': ACCOUNT, 'AWS::Region': REGION, 'AWS::Partition': 'aws', AppStackName: STACK, DeveloperUserName: 'monlume-developer',
  UserPoolId: '', Stage: 'dev', 'ArtifactBucket.Arn': BUCKET_ARN,
  'DataTable.Arn': `arn:aws:dynamodb:${REGION}:${ACCOUNT}:table/monlume-dev-data`, 'OpsTable.Arn': `arn:aws:dynamodb:${REGION}:${ACCOUNT}:table/monlume-dev-ops`,
  'ApiLogGroup.Arn': `arn:aws:logs:${REGION}:${ACCOUNT}:log-group:/monlume/dev/api-lambda`,
  'PurgeLogGroup.Arn': `arn:aws:logs:${REGION}:${ACCOUNT}:log-group:/monlume/dev/purge-worker`,
  CursorKeyParameterName: '/monlume/dev/cursor-signing-key',
};
const refs: Record<string, string> = { LambdaRoleBoundary: BOUNDARY, 'AWS::Region': REGION, 'AWS::NoValue': '__NOVALUE__', ApprovedChangeSetName: 'NOT-APPROVED', DeveloperUserName: 'monlume-developer', RoleBoundaryArn: BOUNDARY };
const getAtts: Record<string, string> = {
  'ArtifactBucket.Arn': BUCKET_ARN, 'CloudFormationExecutionRole.Arn': EXEC_ROLE,
  'DataTable.Arn': `arn:aws:dynamodb:${REGION}:${ACCOUNT}:table/monlume-dev-data`, 'OpsTable.Arn': `arn:aws:dynamodb:${REGION}:${ACCOUNT}:table/monlume-dev-ops`,
};
const conditions: Record<string, boolean> = { HasPoolId: false, ExecuteAllowed: false, DeleteAllowed: false, IsProd: false, UseReservedConcurrency: false };

type Tagged = { __tag: string; v: any };
const tag = (name: string, collection?: 'seq') => ({ tag: name, ...(collection ? { collection } : {}), resolve: (v: any) => ({ __tag: name, v: typeof v?.toJSON === 'function' ? v.toJSON() : v }) as Tagged });
const tags = [tag('!Sub'), tag('!Ref'), tag('!GetAtt'), tag('!If', 'seq'), tag('!Equals', 'seq'), tag('!Not', 'seq')] as any[];
const load = (p: string) => parse(read(p), { logLevel: 'error', customTags: tags, schema: 'core' } as any) as any;

function resolve(x: any): any {
  if (Array.isArray(x)) return x.map(resolve).filter((v) => v !== '__NOVALUE__');
  if (x && typeof x === 'object' && '__tag' in x) {
    const t = x as Tagged;
    switch (t.__tag) {
      case '!Sub': return String(t.v).replace(/\$\{([^}]+)\}/g, (_m, k: string) => { if (!(k in subVars)) throw new Error(`unresolved \${${k}}`); return subVars[k]!; });
      case '!Ref': if (!(t.v in refs)) throw new Error(`unresolved Ref ${t.v}`); return refs[t.v];
      case '!GetAtt': { const k = Array.isArray(t.v) ? t.v.join('.') : String(t.v); if (!(k in getAtts)) throw new Error(`unresolved GetAtt ${k}`); return getAtts[k]; }
      case '!If': { const [c, a, b] = t.v; if (!(c in conditions)) throw new Error(`unknown condition ${c}`); return resolve(conditions[c] ? a : b); }
      default: throw new Error(`unsupported ${t.__tag}`);
    }
  }
  if (x && typeof x === 'object') {
    const out: Record<string, any> = {};
    for (const [k, v] of Object.entries(x)) { const r = resolve(v); if (r !== '__NOVALUE__') out[k] = r; }
    return out;
  }
  return x;
}

// ---------------------------------------------------------------- a small IAM policy evaluator (explicit deny > allow > implicit deny)
type Stmt = { Effect: 'Allow' | 'Deny'; Action?: string | string[]; Resource?: string | string[]; Condition?: Record<string, Record<string, string | string[]>> };
type Ctx = Record<string, string>;
const arr = <T>(v: T | T[] | undefined): T[] => (v === undefined ? [] : Array.isArray(v) ? v : [v]);
const glob = (pattern: string, value: string, ci = false) => new RegExp(`^${pattern.replace(/[.+^${}()|[\]\\]/g, '\\$&').replace(/\*/g, '.*').replace(/\?/g, '.')}$`, ci ? 'i' : '').test(value);
function condOk(c: Stmt['Condition'], ctx: Ctx): boolean {
  if (!c) return true;
  for (const [op, keys] of Object.entries(c)) {
    for (const [key, want] of Object.entries(keys)) {
      const have = Object.entries(ctx).find(([k]) => k.toLowerCase() === key.toLowerCase())?.[1];
      const ifExists = op.endsWith('IfExists');
      if (have === undefined) { if (ifExists) continue; if (op === 'Bool' && arr(want)[0] === 'false') continue; return false; }
      const base = op.replace('IfExists', '');
      const ok = arr(want).some((w) => (base === 'StringEquals' || base === 'ArnEquals' ? have === String(w) : base === 'ArnLike' || base === 'StringLike' ? glob(String(w), have) : base === 'Bool' ? have === String(w) : (() => { throw new Error(`operator ${op}`); })()));
      if (!ok) return false;
    }
  }
  return true;
}
function evaluate(statements: Stmt[], action: string, resource: string, ctx: Ctx = {}): 'Allow' | 'Deny' | 'ImplicitDeny' {
  let allowed = false;
  for (const s of statements) {
    if (!arr(s.Action).some((a) => glob(a, action, true))) continue;
    if (!arr(s.Resource).some((r) => glob(r, resource))) continue;
    if (!condOk(s.Condition, ctx)) continue;
    if (s.Effect === 'Deny') return 'Deny';
    allowed = true;
  }
  return allowed ? 'Allow' : 'ImplicitDeny';
}
const notAllowed = (r: string) => expect(r).not.toBe('Allow');

// ---------------------------------------------------------------- load and resolve
const boot = load('infra/bootstrap.yaml');
const bootRes = boot.Resources as Record<string, any>;
const execStmts: Stmt[] = resolve(bootRes.CloudFormationExecutionRole.Properties.Policies[0].PolicyDocument.Statement);
const devStmts: Stmt[] = resolve(bootRes.DeveloperDeployPolicy.Properties.PolicyDocument.Statement);
const boundaryStmts: Stmt[] = resolve(bootRes.LambdaRoleBoundary.Properties.PolicyDocument.Statement);
const executePolicy = resolve(bootRes.ExecuteChangeSetPolicy.Properties);
const deletePolicy = resolve(bootRes.DeleteStackPolicy.Properties);
const bucketPolicy: Stmt[] = resolve(bootRes.ArtifactBucketPolicy.Properties.PolicyDocument.Statement);
const tpl = load('template.yaml');
const tplRes = tpl.Resources as Record<string, any>;

describe('privilege escalation: the CloudFormation execution role', () => {
  const ev = (a: string, r: string, c: Ctx = {}) => evaluate(execStmts, a, r, c);
  it('cannot modify itself, its boundary, the deployer policies or the developer user', () => {
    for (const a of ['iam:PutRolePolicy', 'iam:AttachRolePolicy', 'iam:UpdateAssumeRolePolicy', 'iam:DeleteRolePermissionsBoundary', 'iam:DeleteRole', 'iam:TagRole']) expect(ev(a, EXEC_ROLE), a).toBe('Deny');
    for (const a of ['iam:CreatePolicyVersion', 'iam:SetDefaultPolicyVersion', 'iam:DeletePolicy', 'iam:DeletePolicyVersion']) {
      expect(ev(a, BOUNDARY), a).toBe('Deny');
      expect(ev(a, `arn:aws:iam::${ACCOUNT}:policy/${STACK}-developer-deploy`), a).toBe('Deny');
    }
    for (const a of ['iam:AttachUserPolicy', 'iam:PutUserPolicy', 'iam:CreateAccessKey', 'iam:CreateLoginProfile']) expect(ev(a, DEV_USER), a).toBe('Deny');
  });
  it('can manage only the two exact runtime role ARNs, never a wildcard or sibling name', () => {
    for (const role of [API_ROLE, PURGE_ROLE]) {
      expect(ev('iam:PutRolePolicy', role)).toBe('Allow');
      expect(ev('iam:DeleteRolePolicy', role)).toBe('Allow');
    }
    for (const evil of ['monlume-dev-evil', 'monlume-dev-admin', 'monlume-dev-api-role2', 'monlume-dev-cfn-exec2', 'monlume-prod-api-role']) {
      const r = `arn:aws:iam::${ACCOUNT}:role/${evil}`;
      for (const a of ['iam:CreateRole', 'iam:PutRolePolicy', 'iam:DeleteRole', 'iam:GetRole', 'iam:PassRole']) notAllowed(ev(a, r, { 'iam:PermissionsBoundary': BOUNDARY, 'iam:PassedToService': 'lambda.amazonaws.com' }));
    }
    const iamAllows = execStmts.filter((s) => s.Effect === 'Allow' && arr(s.Action).some((a) => a.startsWith('iam:')));
    for (const s of iamAllows) for (const r of arr(s.Resource)) expect(r, `${s.Effect}/${JSON.stringify(s.Action)}`).not.toMatch(/\*/);
  });
  it('creates runtime roles only with the exact mandatory boundary; the boundary cannot be removed or swapped', () => {
    expect(ev('iam:CreateRole', API_ROLE)).toBe('ImplicitDeny'); // no boundary in the request
    notAllowed(ev('iam:CreateRole', API_ROLE, { 'iam:PermissionsBoundary': 'arn:aws:iam::aws:policy/AdministratorAccess' }));
    notAllowed(ev('iam:CreateRole', API_ROLE, { 'iam:PermissionsBoundary': `arn:aws:iam::${ACCOUNT}:policy/other` }));
    expect(ev('iam:CreateRole', API_ROLE, { 'iam:PermissionsBoundary': BOUNDARY })).toBe('Allow');
    expect(ev('iam:DeleteRolePermissionsBoundary', API_ROLE)).toBe('Deny');
    expect(ev('iam:DeleteRolePermissionsBoundary', PURGE_ROLE)).toBe('Deny');
    notAllowed(ev('iam:PutRolePermissionsBoundary', API_ROLE, { 'iam:PermissionsBoundary': 'arn:aws:iam::aws:policy/AdministratorAccess' }));
  });
  it('cannot attach managed policies (for example AdministratorAccess) or change a trust policy', () => {
    for (const role of [API_ROLE, PURGE_ROLE]) {
      expect(ev('iam:AttachRolePolicy', role, { 'iam:PolicyARN': 'arn:aws:iam::aws:policy/AdministratorAccess' })).toBe('Deny');
      expect(ev('iam:AttachRolePolicy', role, { 'iam:PolicyARN': 'arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole' })).toBe('Deny');
      expect(ev('iam:UpdateAssumeRolePolicy', role)).toBe('Deny');
    }
    for (const a of ['iam:CreateUser', 'iam:CreateAccessKey', 'iam:CreatePolicy', 'iam:CreateServiceLinkedRole']) expect(ev(a, '*'), a).toBe('Deny');
  });
  it('passes only the two runtime roles, only to Lambda', () => {
    expect(ev('iam:PassRole', API_ROLE, { 'iam:PassedToService': 'lambda.amazonaws.com' })).toBe('Allow');
    notAllowed(ev('iam:PassRole', API_ROLE, { 'iam:PassedToService': 'ec2.amazonaws.com' }));
    notAllowed(ev('iam:PassRole', API_ROLE));
    notAllowed(ev('iam:PassRole', EXEC_ROLE, { 'iam:PassedToService': 'lambda.amazonaws.com' }));
    notAllowed(ev('iam:PassRole', `arn:aws:iam::${ACCOUNT}:role/anything-else`, { 'iam:PassedToService': 'lambda.amazonaws.com' }));
  });
  it('creates Cognito user pools only when tagged for MonLume dev, and manages only tagged pools', () => {
    notAllowed(ev('cognito-idp:CreateUserPool', '*', { 'aws:RequestedRegion': REGION }));
    notAllowed(ev('cognito-idp:CreateUserPool', '*', { 'aws:RequestedRegion': REGION, 'aws:RequestTag/app': 'other', 'aws:RequestTag/stage': 'dev' }));
    expect(ev('cognito-idp:CreateUserPool', '*', { 'aws:RequestedRegion': REGION, 'aws:RequestTag/app': 'monlume', 'aws:RequestTag/stage': 'dev' })).toBe('Allow');
    const pool = `arn:aws:cognito-idp:${REGION}:${ACCOUNT}:userpool/us-east-1_abc123`;
    expect(ev('cognito-idp:UpdateUserPoolClient', pool, { 'aws:ResourceTag/app': 'monlume', 'aws:ResourceTag/stage': 'dev' })).toBe('Allow');
    notAllowed(ev('cognito-idp:UpdateUserPoolClient', pool, { 'aws:ResourceTag/app': 'someone-else', 'aws:ResourceTag/stage': 'dev' }));
    notAllowed(ev('cognito-idp:DeleteUserPool', pool)); // untagged
    expect(ev('cognito-idp:AdminCreateUser', pool, { 'aws:ResourceTag/app': 'monlume', 'aws:ResourceTag/stage': 'dev' })).toBe('ImplicitDeny'); // user admin is the developer's, not CloudFormation's
  });
  it('may expand the SAM transform (CloudFormation uses this role for it) but may not create or execute change sets on stacks', () => {
    expect(ev('cloudformation:CreateChangeSet', `arn:aws:cloudformation:${REGION}:aws:transform/Serverless-2016-10-31`)).toBe('Allow');
    for (const r of [`arn:aws:cloudformation:${REGION}:aws:transform/Include`, `arn:aws:cloudformation:${REGION}:${ACCOUNT}:stack/${STACK}/x`, `arn:aws:cloudformation:${REGION}:${ACCOUNT}:stack/${STACK}-bootstrap/x`]) {
      for (const a of ['cloudformation:CreateChangeSet', 'cloudformation:ExecuteChangeSet', 'cloudformation:UpdateStack']) notAllowed(ev(a, r));
    }
  });
  it('is not a wildcard-action role', () => {
    for (const s of execStmts.filter((x) => x.Effect === 'Allow')) for (const a of arr(s.Action)) expect(a, `${a}`).not.toMatch(/^\*$|^[a-z0-9-]+:\*$/);
    for (const a of ['sts:AssumeRole', 's3:DeleteObject', 's3:PutBucketPolicy', 'iam:ListUsers', 'ec2:RunInstances', 'kms:CreateKey', 'secretsmanager:CreateSecret']) notAllowed(ev(a, '*'));
  });
});

describe('unauthorized deployment execution: the developer identity', () => {
  const ev = (a: string, r: string, c: Ctx = {}) => evaluate(devStmts, a, r, c);
  const stack = `arn:aws:cloudformation:${REGION}:${ACCOUNT}:stack/${STACK}/*`;
  it('cannot touch IAM beyond passing the execution role to CloudFormation', () => {
    for (const a of ['iam:CreateRole', 'iam:PutRolePolicy', 'iam:AttachRolePolicy', 'iam:CreatePolicyVersion', 'iam:CreateAccessKey', 'iam:DeleteRolePermissionsBoundary', 'iam:UpdateAssumeRolePolicy']) notAllowed(ev(a, API_ROLE));
    for (const a of ['iam:CreateRole', 'iam:PutRolePolicy', 'iam:AttachRolePolicy', 'iam:DeleteRolePermissionsBoundary']) expect(ev(a, '*'), a).toBe('Deny');
    expect(ev('iam:PassRole', EXEC_ROLE, { 'iam:PassedToService': 'cloudformation.amazonaws.com' })).toBe('Allow');
    notAllowed(ev('iam:PassRole', EXEC_ROLE, { 'iam:PassedToService': 'lambda.amazonaws.com' }));
    notAllowed(ev('iam:PassRole', API_ROLE, { 'iam:PassedToService': 'lambda.amazonaws.com' }));
    notAllowed(ev('iam:PassRole', `arn:aws:iam::${ACCOUNT}:role/AdminRole`, { 'iam:PassedToService': 'cloudformation.amazonaws.com' }));
  });
  it('can create change sets only through the scoped execution role', () => {
    expect(ev('cloudformation:CreateChangeSet', stack)).toBe('ImplicitDeny'); // no role named
    notAllowed(ev('cloudformation:CreateChangeSet', stack, { 'cloudformation:RoleArn': `arn:aws:iam::${ACCOUNT}:role/AdministratorRole` }));
    expect(ev('cloudformation:CreateChangeSet', stack, { 'cloudformation:RoleArn': EXEC_ROLE })).toBe('Allow');
    notAllowed(ev('cloudformation:CreateChangeSet', `arn:aws:cloudformation:${REGION}:${ACCOUNT}:stack/other-stack/*`, { 'cloudformation:RoleArn': EXEC_ROLE }));
  });
  it('cannot execute a change set or delete the stack by default; execution is pinned to one change set name when enabled', () => {
    notAllowed(ev('cloudformation:ExecuteChangeSet', stack));
    notAllowed(ev('cloudformation:DeleteStack', stack, { 'cloudformation:RoleArn': EXEC_ROLE }));
    expect(executePolicy.Users, 'ExecuteChangeSetPolicy must not be attached by default').toBeUndefined();
    expect(deletePolicy.Users, 'DeleteStackPolicy must not be attached by default').toBeUndefined();
    expect(boot.Parameters.AllowExecuteChangeSet.Default).toBe('false');
    expect(boot.Parameters.ApprovedChangeSetName.Default).toBe('NOT-APPROVED');
    const exec = executePolicy.PolicyDocument.Statement as Stmt[];
    notAllowed(evaluate(exec, 'cloudformation:ExecuteChangeSet', stack, { 'cloudformation:ChangeSetName': 'monlume-dev-latest' }));
    expect(evaluate(exec, 'cloudformation:ExecuteChangeSet', stack, { 'cloudformation:ChangeSetName': 'NOT-APPROVED' })).toBe('Allow'); // only matches the placeholder, never a real name
    notAllowed(evaluate(exec, 'cloudformation:ExecuteChangeSet', stack)); // no name, no execution
  });
  it('can read bootstrap outputs (required by changeset.sh) and nothing else about other stacks', () => {
    expect(ev('cloudformation:DescribeStacks', `arn:aws:cloudformation:${REGION}:${ACCOUNT}:stack/${STACK}-bootstrap/abc`)).toBe('Allow');
    expect(ev('cloudformation:DescribeStacks', `arn:aws:cloudformation:${REGION}:${ACCOUNT}:stack/${STACK}/abc`)).toBe('Allow');
    notAllowed(ev('cloudformation:DescribeStacks', `arn:aws:cloudformation:${REGION}:${ACCOUNT}:stack/some-other-stack/abc`));
    notAllowed(ev('cloudformation:UpdateStack', `arn:aws:cloudformation:${REGION}:${ACCOUNT}:stack/${STACK}-bootstrap/abc`));
    notAllowed(ev('cloudformation:CreateChangeSet', `arn:aws:cloudformation:${REGION}:${ACCOUNT}:stack/${STACK}-bootstrap/abc`, { 'cloudformation:RoleArn': EXEC_ROLE }));
  });
  it('Cognito administration is limited to MonLume dev tagged pools', () => {
    const pool = `arn:aws:cognito-idp:${REGION}:${ACCOUNT}:userpool/us-east-1_abc123`;
    expect(ev('cognito-idp:AdminCreateUser', pool, { 'aws:ResourceTag/app': 'monlume', 'aws:ResourceTag/stage': 'dev' })).toBe('Allow');
    notAllowed(ev('cognito-idp:AdminCreateUser', pool, { 'aws:ResourceTag/app': 'other', 'aws:ResourceTag/stage': 'dev' }));
    notAllowed(ev('cognito-idp:AdminCreateUser', pool));
    for (const a of ['cognito-idp:DeleteUserPool', 'cognito-idp:UpdateUserPool', 'cognito-idp:TagResource', 'cognito-idp:UpdateUserPoolClient']) notAllowed(ev(a, pool, { 'aws:ResourceTag/app': 'monlume', 'aws:ResourceTag/stage': 'dev' }));
  });
  it('artifacts: no deletes or bucket-setting changes, even through the bucket policy', () => {
    const obj = `${BUCKET_ARN}/monlume-dev/abc`;
    for (const a of ['s3:DeleteObject', 's3:DeleteObjectVersion', 's3:PutBucketVersioning', 's3:PutLifecycleConfiguration', 's3:PutBucketPolicy']) {
      notAllowed(ev(a, obj));
      expect(evaluate(bucketPolicy.filter((s) => s.Effect === 'Deny' && JSON.stringify((s as any).Principal ?? '').includes('monlume-developer')), a, obj), a).toBe('Deny');
    }
    expect(ev('s3:PutObject', obj)).toBe('Allow');
    expect(ev('s3:GetObjectVersion', obj)).toBe('Allow');
    expect(bootRes.ArtifactBucket.Properties.VersioningConfiguration.Status).toBe('Enabled');
  });
  it('cannot read the cursor key', () => {
    notAllowed(ev('ssm:GetParameter', `arn:aws:ssm:${REGION}:${ACCOUNT}:parameter/monlume/dev/cursor-signing-key`));
    expect(ev('ssm:PutParameter', `arn:aws:ssm:${REGION}:${ACCOUNT}:parameter/monlume/dev/cursor-signing-key`)).toBe('Allow');
  });
});

describe('boundary and runtime roles in template.yaml', () => {
  const roles = Object.entries(tplRes).filter(([, r]) => r.Type === 'AWS::IAM::Role');
  it('there are exactly two named runtime roles, both inside the permissions boundary, matching the execution role allowlist', () => {
    expect(roles.map(([n]) => n).sort()).toEqual(['ApiFunctionRole', 'PurgeFunctionRole']);
    for (const [name, r] of roles) {
      expect(JSON.stringify(r.Properties.PermissionsBoundary), name).toContain('RoleBoundaryArn');
      expect(r.Properties.ManagedPolicyArns, name).toBeUndefined();
      const roleName = String(r.Properties.RoleName.v).replace('${Stage}', 'dev');
      expect([API_ROLE, PURGE_ROLE]).toContain(`arn:aws:iam::${ACCOUNT}:role/${roleName}`);
    }
  });
  it('the boundary parameter is mandatory: no default, pinned pattern', () => {
    const p = tpl.Parameters.RoleBoundaryArn;
    expect(p.Default).toBeUndefined();
    expect(p.AllowedPattern).toBe('^arn:aws:iam::[0-9]{12}:policy/monlume-dev-lambda-boundary$');
    expect(read('template.yaml')).not.toMatch(/HasBoundary|PermissionsBoundary: !If/);
  });
  it('functions use the explicit roles and carry no policies of their own', () => {
    for (const [n, r] of Object.entries(tplRes).filter(([, x]) => x.Type === 'AWS::Serverless::Function')) {
      expect(JSON.stringify(r.Properties.Role), n).toContain('FunctionRole');
      expect(r.Properties.Policies, n).toBeUndefined();
      expect(r.Properties.PermissionsBoundary, n).toBeUndefined();
    }
  });
  it('every action in each runtime role is within the boundary, with no wildcard action or resource', () => {
    for (const [name, r] of roles) {
      const stmts = resolve(r.Properties.Policies[0].PolicyDocument.Statement) as Stmt[];
      for (const s of stmts) {
        expect(s.Effect).toBe('Allow');
        for (const a of arr(s.Action)) {
          expect(a, name).not.toMatch(/\*/);
          for (const res of arr(s.Resource)) {
            expect(res, name).not.toMatch(/^\*$/);
            expect(evaluate(boundaryStmts, a, res.replace(/:\*$/, ':*'), { 'kms:ViaService': 'x' }), `${name} ${a} ${res}`).toBe('Allow');
          }
        }
      }
    }
  });
  it('the boundary itself grants no IAM, no wildcard resources and no table administration', () => {
    const text = JSON.stringify(boundaryStmts);
    expect(text).not.toMatch(/"iam:|dynamodb:(Scan|CreateTable|DeleteTable|UpdateTable)|"Resource":"\*"/);
  });
  it('the user pool carries the tags that the Cognito IAM conditions require', () => {
    expect(tplRes.UserPool.Properties.UserPoolTags.app).toBe('monlume');
    expect(JSON.stringify(tplRes.UserPool.Properties.UserPoolTags.stage)).toContain('Stage');
  });
});

describe('bootstrap stack hygiene', () => {
  it('grants no administrator access and no wildcard Allow actions', () => {
    expect(read('infra/bootstrap.yaml')).not.toMatch(/AdministratorAccess/);
    for (const stmts of [execStmts, devStmts, boundaryStmts]) for (const s of stmts.filter((x) => x.Effect === 'Allow')) for (const a of arr(s.Action)) expect(a).not.toMatch(/^\*$|:\*$/);
  });
  it('trust is the CloudFormation service principal only, with no unverified source conditions', () => {
    const trust = resolve(bootRes.CloudFormationExecutionRole.Properties.AssumeRolePolicyDocument.Statement);
    expect(trust).toEqual([{ Effect: 'Allow', Principal: { Service: 'cloudformation.amazonaws.com' }, Action: 'sts:AssumeRole' }]);
  });
  it('artifact bucket is private, versioned, encrypted, TLS-only and expires objects', () => {
    const b = bootRes.ArtifactBucket.Properties;
    expect(Object.values(b.PublicAccessBlockConfiguration)).toEqual([true, true, true, true]);
    expect(b.BucketEncryption.ServerSideEncryptionConfiguration[0].ServerSideEncryptionByDefault.SSEAlgorithm).toBe('AES256');
    expect(b.LifecycleConfiguration.Rules[0].ExpirationInDays).toBeLessThanOrEqual(90);
    expect(JSON.stringify(bootRes.ArtifactBucketPolicy.Properties.PolicyDocument)).toContain('aws:SecureTransport');
  });
});

// ---------------------------------------------------------------- deployment scripts
describe('deployment scripts (scripts/aws)', () => {
  const dir = join(root, 'scripts', 'aws');
  const files = readdirSync(dir).filter((f) => f.endsWith('.sh'));
  it('pin the approved account, user and isolated profile, and never read ~/.aws', () => {
    const env = read('scripts/aws/env.sh');
    expect(env).toContain('MONLUME_EXPECTED_ACCOUNT="845346050401"');
    expect(env).toContain('user/monlume-developer');
    expect(env).toContain('AWS_PROFILE="monlume-dev"');
    expect(env).toContain('AWS_REGION="us-east-1"');
    expect(env).toContain('.aws-monlume/config');
    expect(env).not.toMatch(/\.aws\/(config|credentials)/);
  });
  it('every script that calls AWS verifies the identity first; none can use root', () => {
    for (const f of files.filter((x) => !['env.sh', 'lib.sh', 'verify-before-changeset.sh'].includes(x))) expect(read(`scripts/aws/${f}`), f).toMatch(/require_identity/);
    expect(read('scripts/aws/lib.sh')).toContain(':root');
  });
  it('never print or pass secrets; the cursor key is created in memory by the Node SDK, not through stdin or argv', () => {
    const sh = read('scripts/aws/create-cursor-key.sh');
    const mjs = read('scripts/aws/create-cursor-key.mjs');
    expect(sh).toContain('create-cursor-key.mjs');
    expect(sh).not.toMatch(/cli-input-json|\/dev\/stdin|openssl|put-parameter|echo[^\n]*\$key/);
    expect(mjs).toContain("from 'node:crypto'");
    expect(mjs).toContain('Overwrite: false');
    expect(mjs).not.toMatch(/writeFile|child_process|execFile|spawn/);
    for (const f of files) expect(read(`scripts/aws/${f}`), f).not.toMatch(/AWS_SECRET_ACCESS_KEY=|aws configure (list|export)|--debug|set -x/);
  });
  it('the change set gate enforces Node 24, install, check, build, audit and SAM validation before anything is created', () => {
    const gate = read('scripts/aws/verify-before-changeset.sh');
    for (const needle of ["24.*", 'npm ci', 'npm run check', 'npm run build', 'npm audit --audit-level=high', 'sam validate --lint', 'deploy/backend-dev-aws', 'git status --porcelain']) expect(gate, needle).toContain(needle);
    const cs = read('scripts/aws/changeset.sh');
    expect(cs.indexOf('verify-before-changeset.sh')).toBeGreaterThan(-1);
    expect(cs.indexOf('verify-before-changeset.sh')).toBeLessThan(cs.indexOf('create-change-set'));
    expect(cs.indexOf('verify-before-changeset.sh')).toBeLessThan(cs.indexOf('sam package'));
  });
  it('change sets are created with the execution role and the named-IAM capability, never executed, and pinned by version', () => {
    const cs = read('scripts/aws/changeset.sh');
    expect(cs).toContain('create-change-set');
    expect(cs).toContain('--role-arn');
    expect(cs).toContain('CAPABILITY_NAMED_IAM');
    expect(cs).not.toMatch(/execute-change-set/);
    expect(cs).toContain('pin-artifacts.mjs');
    expect(cs).toContain('get-bucket-versioning');
    expect(cs).not.toMatch(/sort_by|reverse\(|\[-1\]|latest=/); // never "latest change set"
    expect(read('samconfig.example.toml')).toContain('CAPABILITY_NAMED_IAM');
  });
  it('execution requires the exact change set ARN and changes digest, and re-verifies the reviewed state', () => {
    const ex = read('scripts/aws/execute-changeset.sh');
    expect(ex).toContain('I_APPROVE_CHANGESET_ARN:?');
    expect(ex).toContain('I_APPROVE_DIGEST:?');
    expect(ex).toContain('changeSet/monlume-dev-');
    expect(ex).toContain('CREATE_COMPLETE');
    expect(ex).toContain('digest mismatch');
    expect(ex).toContain('--version-id');
    expect(ex).toContain('execute-change-set --change-set-name "$arn"');
    expect(ex).not.toMatch(/list-change-sets|sort_by|latest/);
  });
  it('classifies AWS errors: access denied, missing, auth, throttled and other', () => {
    const home = mkdtempSync(join(tmpdir(), 'monlume-home-'));
    mkdirSync(join(home, '.aws-monlume'));
    writeFileSync(join(home, '.aws-monlume', 'config'), '[profile monlume-dev]\nregion = us-east-1\n');
    const cases: [string, string][] = [
      ['An error occurred (AccessDenied) when calling the GetBucketVersioning operation: Access Denied', 'ACCESS_DENIED'],
      ['User: arn:aws:iam::1:user/x is not authorized to perform: cloudformation:DescribeStacks on resource', 'ACCESS_DENIED'],
      ['An error occurred (ValidationError) when calling the DescribeStacks operation: Stack with id monlume-dev does not exist', 'MISSING'],
      ['An error occurred (ParameterNotFound) when calling the GetParameter operation', 'MISSING'],
      ['An error occurred (ExpiredToken) when calling the GetCallerIdentity operation', 'AUTH'],
      ['Unable to locate credentials. You can configure credentials by running "aws configure".', 'AUTH'],
      ['An error occurred (ThrottlingException) when calling the X operation: Rate exceeded', 'THROTTLED'],
      ['Could not connect to the endpoint URL', 'OTHER'],
    ];
    for (const [text, want] of cases) {
      const r = spawnSync('bash', ['-c', 'source "$1"; classify_aws_error "$2"', '_', join(dir, 'lib.sh'), text], { env: { PATH: process.env.PATH ?? '', HOME: home }, encoding: 'utf8' });
      expect(r.stdout.trim(), text).toBe(want);
    }
    const pre = read('scripts/aws/preflight.sh');
    expect(pre).toContain('probe ');
    expect(pre).toContain('ACCESS_DENIED');
  });
  it('lib.sh refuses ambient AWS credentials', () => {
    const home = mkdtempSync(join(tmpdir(), 'monlume-home-'));
    mkdirSync(join(home, '.aws-monlume'));
    writeFileSync(join(home, '.aws-monlume', 'config'), '[profile monlume-dev]\n');
    const r = spawnSync('bash', ['-c', 'source "$1"'], { env: { PATH: process.env.PATH ?? '', HOME: home, AWS_ACCESS_KEY_ID: 'x' }, encoding: 'utf8', input: '' });
    expect(r.status).not.toBe(0);
  });
  it('pin-artifacts pins every function to an S3 version and refuses unversioned or unpackaged artifacts', async () => {
    const modPath = join(dir, 'pin-artifacts.mjs');
    const { pinTemplate } = (await import(/* @vite-ignore */ modPath)) as { pinTemplate: (d: any, l: (b: string, k: string) => string | undefined) => any[] };
    const doc = () => ({ Resources: { A: { Type: 'AWS::Serverless::Function', Properties: { CodeUri: 's3://bkt/monlume-dev/abc/one' } }, B: { Type: 'AWS::Serverless::Function', Properties: { CodeUri: 's3://bkt/monlume-dev/abc/two' } }, T: { Type: 'AWS::DynamoDB::Table', Properties: {} } } });
    const d = doc();
    const pinned = pinTemplate(d, (b, k) => `v-${k.split('/').pop()}`);
    expect(pinned).toHaveLength(2);
    expect(d.Resources.A.Properties.CodeUri).toEqual({ Bucket: 'bkt', Key: 'monlume-dev/abc/one', Version: 'v-one' });
    expect(() => pinTemplate(doc(), () => undefined)).toThrow(/version id/);
    expect(() => pinTemplate(doc(), () => 'null')).toThrow(/version id/);
    expect(() => pinTemplate({ Resources: { A: { Type: 'AWS::Serverless::Function', Properties: { CodeUri: '.' } } } }, () => 'v')).toThrow(/s3:\/\//);
  });
});
