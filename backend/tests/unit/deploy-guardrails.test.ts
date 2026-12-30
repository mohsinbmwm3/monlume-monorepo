import { readFileSync, readdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parse } from 'yaml';
import { describe, expect, it } from 'vitest';

const root = join(dirname(fileURLToPath(import.meta.url)), '..', '..');
const read = (p: string) => readFileSync(join(root, p), 'utf8');
const tags = ['!Ref', '!Sub', '!GetAtt', '!If', '!Equals', '!Not'].map((tag) => ({ tag, resolve: (v: unknown) => v, identify: () => false }));
const boot = parse(read('infra/bootstrap.yaml'), { logLevel: 'error', customTags: tags }) as any;
const res = boot.Resources as Record<string, any>;
const statements = (name: string): any[] => {
  const r = res[name].Properties;
  return (r.PolicyDocument ?? r.Policies[0].PolicyDocument).Statement;
};

describe('AWS bootstrap stack (infra/bootstrap.yaml)', () => {
  it('grants no administrator access and no wildcard actions', () => {
    const text = read('infra/bootstrap.yaml');
    expect(text).not.toMatch(/AdministratorAccess/);
    for (const name of ['CloudFormationExecutionRole', 'DeveloperDeployPolicy', 'LambdaRoleBoundary', 'ExecuteChangeSetPolicy', 'DeleteStackPolicy']) {
      for (const st of statements(name).filter((x) => x.Effect === 'Allow')) {
        const actions = ([] as string[]).concat(st.Action);
        for (const a of actions) expect(a, `${name}/${st.Sid}`).not.toMatch(/^\*$|:\*$/);
      }
    }
  });
  it('limits role creation to monlume-dev-* roles that carry the permissions boundary, and PassRole to Lambda', () => {
    const exec = statements('CloudFormationExecutionRole');
    const create = exec.find((s) => s.Sid === 'LambdaRolesOnlyWithBoundary');
    expect(create.Condition.StringEquals['iam:PermissionsBoundary']).toBeDefined();
    expect(JSON.stringify(create.Resource)).toContain('role/${AppStackName}-*');
    const pass = exec.find((s) => s.Sid === 'PassLambdaRolesToLambdaOnly');
    expect(pass.Condition.StringEquals['iam:PassedToService']).toBe('lambda.amazonaws.com');
    const attach = exec.find((s) => s.Sid === 'AttachOnlyBasicExecution');
    expect(JSON.stringify(attach.Condition)).toContain('AWSLambdaBasicExecutionRole');
  });
  it('the developer identity cannot touch IAM, and may only pass the execution role to CloudFormation', () => {
    const dev = statements('DeveloperDeployPolicy');
    const pass = dev.find((s) => s.Sid === 'PassOnlyTheExecutionRoleToCloudFormation');
    expect(pass.Condition.StringEquals['iam:PassedToService']).toBe('cloudformation.amazonaws.com');
    const iamActions = dev.filter((s) => s.Effect === 'Allow').flatMap((s) => ([] as string[]).concat(s.Action)).filter((a) => a.startsWith('iam:'));
    expect(new Set(iamActions)).toEqual(new Set(['iam:PassRole', 'iam:GetRole']));
    expect(dev.some((s) => s.Effect === 'Deny' && ([] as string[]).concat(s.Action).includes('iam:CreateAccessKey'))).toBe(true);
  });
  it('change sets must name the scoped execution role; execution and deletion are separate, off by default', () => {
    const cs = statements('DeveloperDeployPolicy').find((s) => s.Sid === 'ChangeSetsViaScopedRoleOnly');
    expect(cs.Condition.StringEquals['cloudformation:RoleARN']).toBeDefined(); // not IfExists: omitting the role is denied
    expect(boot.Parameters.AllowExecuteChangeSet.Default).toBe('false');
    expect(boot.Parameters.AllowStackDeletion.Default).toBe('false');
    expect(JSON.stringify(res.ExecuteChangeSetPolicy.Properties.Users)).toContain('ExecuteAllowed');
    expect(JSON.stringify(res.DeleteStackPolicy.Properties.Users)).toContain('DeleteAllowed');
  });
  it('artifact bucket is private, encrypted, TLS-only and expires objects', () => {
    const b = res.ArtifactBucket.Properties;
    expect(Object.values(b.PublicAccessBlockConfiguration)).toEqual([true, true, true, true]);
    expect(b.BucketEncryption.ServerSideEncryptionConfiguration[0].ServerSideEncryptionByDefault.SSEAlgorithm).toBe('AES256');
    expect(b.LifecycleConfiguration.Rules[0].ExpirationInDays).toBeLessThanOrEqual(30);
    expect(JSON.stringify(res.ArtifactBucketPolicy.Properties.PolicyDocument)).toContain('aws:SecureTransport');
  });
  it('the Lambda boundary allows only the app tables, own logs and the one cursor key', () => {
    const text = JSON.stringify(statements('LambdaRoleBoundary'));
    expect(text).toContain('/monlume/dev/cursor-signing-key');
    expect(text).not.toMatch(/dynamodb:(Scan|CreateTable|DeleteTable)/);
    expect(text).not.toContain('"Resource":"*"');
  });
});

describe('deployment scripts (scripts/aws)', () => {
  const dir = join(root, 'scripts', 'aws');
  const files = readdirSync(dir).filter((f) => f.endsWith('.sh'));
  it('pin the approved account, user and isolated profile', () => {
    const env = read('scripts/aws/env.sh');
    expect(env).toContain('MONLUME_EXPECTED_ACCOUNT="845346050401"');
    expect(env).toContain('user/monlume-developer');
    expect(env).toContain('AWS_PROFILE="monlume-dev"');
    expect(env).toContain('AWS_REGION="us-east-1"');
    expect(env).toContain('.aws-monlume/config');
    expect(env).not.toMatch(/\.aws\/(config|credentials)/);
  });
  it('every script that calls AWS verifies the identity first, and none can use root', () => {
    for (const f of files.filter((x) => !['env.sh', 'lib.sh'].includes(x))) expect(read(`scripts/aws/${f}`), f).toMatch(/require_identity/);
    const lib = read('scripts/aws/lib.sh');
    expect(lib).toContain(':root');
    expect(lib).toContain('MONLUME_EXPECTED_USER_ARN');
  });
  it('never echo the cursor key or credentials', () => {
    const t = read('scripts/aws/create-cursor-key.sh');
    expect(t).not.toMatch(/echo[^\n]*\$key|printf[^\n]*\$key[^\n]*\n(?![^\n]*\|)/);
    expect(t).toContain('file:///dev/stdin');
    for (const f of files) expect(read(`scripts/aws/${f}`), f).not.toMatch(/AWS_SECRET_ACCESS_KEY=|aws configure (list|export)|--debug/);
  });
  it('change set creation never executes; execution needs an explicit approval variable', () => {
    expect(read('scripts/aws/changeset.sh')).toContain('--no-execute-changeset');
    expect(read('scripts/aws/execute-changeset.sh')).toContain('I_APPROVE_CHANGESET:?');
  });
});
