import { describe, expect, it } from 'vitest';
import { ACCOUNT, API_ROLE, BUCKET_ARN, PURGE_ROLE, REGION, STACK, evaluate, load, read, resolve, type Ctx, type Stmt } from '../cfn-iam.js';

/**
 * Deployment permission audit. infra/provider-permissions.json is a snapshot of the permissions AWS declares for the
 * create, read, update and delete handlers of every resource type in the stack. Each one must either be allowed for the
 * execution role on this stack's resources, or be listed under notGranted with a reason tied to properties we do not use.
 */
interface Exclusion { actions: string[]; reason: string; absent: string[] }
interface TypeEntry { handlers: Record<'create' | 'read' | 'update' | 'delete' | 'tagging', string[]>; notGranted: Exclusion[] }
const snapshot = JSON.parse(read('infra/provider-permissions.json')) as { types: Record<string, TypeEntry> };
const boot = load('infra/bootstrap.yaml');
const execPolicy = resolve(boot.Resources.CloudFormationExecutionRole.Properties.Policies[0].PolicyDocument) as { Statement: Stmt[] };
const tpl = load('template.yaml').Resources as Record<string, { Type: string; Properties: Record<string, any> }>;

// What the SAM transform produces for the SAM types used here (checked against the SAM translator).
const SAM: Record<string, string[]> = {
  'AWS::Serverless::Function': ['AWS::Lambda::Function', 'AWS::Lambda::Permission', 'AWS::Events::Rule'],
  'AWS::Serverless::HttpApi': ['AWS::ApiGatewayV2::Api', 'AWS::ApiGatewayV2::Stage'],
};
const deployedTypes = [...new Set(Object.values(tpl).flatMap((r) => SAM[r.Type] ?? [r.Type]))].sort();
const sourcesOf = (type: string) => Object.values(tpl).filter((r) => (SAM[r.Type] ?? [r.Type]).includes(type));

const regional = (service: string, rest: string) => `arn:aws:${service}:${REGION}:${ACCOUNT}:${rest}`;
const api = (path: string) => `arn:aws:apigateway:${REGION}::${path}`;
const POOL = regional('cognito-idp', 'userpool/us-east-1_abc123');
/** Representative ARNs of the resources this stack creates; every granted action must work on all of them. */
const RESOURCES: Record<string, string[]> = {
  'AWS::Budgets::Budget': [`arn:aws:budgets::${ACCOUNT}:budget/${STACK}-monthly`],
  'AWS::DynamoDB::Table': [regional('dynamodb', `table/${STACK}-data`), regional('dynamodb', `table/${STACK}-ops`)],
  'AWS::Cognito::UserPool': [POOL], 'AWS::Cognito::UserPoolClient': [POOL], 'AWS::Cognito::UserPoolDomain': [POOL], 'AWS::Cognito::UserPoolResourceServer': [POOL],
  'AWS::ApiGatewayV2::Api': [api('/apis'), api('/apis/a1b2c3'), api('/tags/x')],
  'AWS::ApiGatewayV2::Stage': [api('/apis/a1b2c3/stages'), api('/apis/a1b2c3/stages/$default')],
  'AWS::CloudWatch::Alarm': [regional('cloudwatch', `alarm:${STACK}-LambdaErrorsAlarm-ABC`)],
  'AWS::Events::Rule': [regional('events', `rule/${STACK}-PurgeFunctionEvery15Minutes-ABC`)],
  'AWS::IAM::Role': [API_ROLE, PURGE_ROLE],
  'AWS::Lambda::Function': [regional('lambda', `function:${STACK}-api`), regional('lambda', `function:${STACK}-purge`)],
  'AWS::Lambda::Permission': [regional('lambda', `function:${STACK}-api`), regional('lambda', `function:${STACK}-purge`)],
  'AWS::Logs::LogGroup': ['api-lambda', 'http-api-access', 'purge-worker'].map((n) => regional('logs', `log-group:/monlume/dev/${n}`)),
  'AWS::SNS::Topic': [regional('sns', `${STACK}-AlertTopic-ABC`)],
};
const targetsFor = (type: string, action: string): string[] => {
  const a = action.toLowerCase();
  if (a.startsWith('s3:')) return [`${BUCKET_ARN}/monlume-dev/abc/artifact`];
  if (a === 'billing:getbillingviewdata') return [`arn:aws:billing::${ACCOUNT}:billingview/primary`];
  if (a === 'iam:passrole') return [API_ROLE, PURGE_ROLE];
  return RESOURCES[type]!;
};
const NEW_POOL: Ctx = { 'aws:RequestTag/app': 'monlume', 'aws:RequestTag/stage': 'dev', 'aws:RequestedRegion': REGION };
const OWN_POOL: Ctx = { 'aws:ResourceTag/app': 'monlume', 'aws:ResourceTag/stage': 'dev', 'aws:RequestedRegion': REGION };
const contextFor = (type: string, handler: string, action: string): Ctx => {
  if (action === 'iam:PassRole' && type === 'AWS::Lambda::Function') return { 'iam:PassedToService': 'lambda.amazonaws.com' };
  if (type === 'AWS::IAM::Role') return { 'iam:PermissionsBoundary': `arn:aws:iam::${ACCOUNT}:policy/${STACK}-lambda-boundary` };
  if (action === 'cognito-idp:CreateUserPool' || (type === 'AWS::Cognito::UserPool' && handler === 'create' && action === 'cognito-idp:TagResource')) return NEW_POOL;
  return type.startsWith('AWS::Cognito::') ? OWN_POOL : {};
};

function missing(statements: Stmt[]): string[] {
  const out: string[] = [];
  for (const type of deployedTypes) {
    const entry = snapshot.types[type];
    if (!entry) { out.push(`${type}: no snapshot`); continue; }
    const excluded = new Set(entry.notGranted.flatMap((x) => x.actions));
    for (const [handler, actions] of Object.entries(entry.handlers)) {
      for (const action of actions) {
        if (excluded.has(action)) continue;
        for (const arn of targetsFor(type, action)) if (evaluate(statements, action, arn, contextFor(type, handler, action)) !== 'Allow') out.push(`${type} ${handler}: ${action} on ${arn}`);
      }
    }
  }
  return out;
}
const without = (action: string) => execPolicy.Statement.map((s) => (s.Effect === 'Allow' ? { ...s, Action: [s.Action ?? []].flat().filter((a) => a !== action) } : s));

describe('CloudFormation execution role vs the permissions AWS declares per resource type', () => {
  it('has a snapshot for exactly the resource types the stack deploys', () => {
    expect(Object.keys(snapshot.types).sort()).toEqual(deployedTypes);
    expect(Object.keys(RESOURCES).sort()).toEqual(deployedTypes);
  });
  it('allows every declared create, read, update, delete and tagging permission that is not explicitly excluded', () => {
    expect(missing(execPolicy.Statement)).toEqual([]);
  });
  it.each(['budgets:TagResource', 'billing:GetBillingViewData', 'apigateway:TagResource', 'cognito-idp:TagResource', 'events:ListTargetsByRule', 'dynamodb:GetResourcePolicy', 'logs:DescribeIndexPolicies', 'lambda:GetRuntimeManagementConfig'])('would have caught a missing %s', (action) => {
    expect(missing(without(action)).some((m) => m.includes(action))).toBe(true);
  });
  it('every exclusion is real, still declared by AWS, has a reason, and names features the template does not use', () => {
    for (const [type, entry] of Object.entries(snapshot.types)) {
      const declared = new Set(Object.values(entry.handlers).flat());
      for (const x of entry.notGranted) {
        expect(x.reason.length, type).toBeGreaterThan(5);
        for (const a of x.actions) expect(declared.has(a), `${type} ${a} is not declared`).toBe(true);
        for (const path of x.absent) {
          for (const r of sourcesOf(type)) {
            const value = path.split('.').reduce<any>((v, k) => v?.[k], r.Properties);
            expect(value, `${type} now uses ${path}; grant ${x.actions.join(', ')} or reconsider`).toBeUndefined();
          }
        }
      }
    }
  });
  it('tags a pool only while creating it: never an existing pool of another app, and never without the MonLume tags', () => {
    const ev = (c: Ctx) => evaluate(execPolicy.Statement, 'cognito-idp:TagResource', POOL, c);
    expect(ev(NEW_POOL)).toBe('Allow');
    expect(ev({ ...NEW_POOL, 'aws:ResourceTag/app': 'other' })).not.toBe('Allow');
    expect(ev({ 'aws:RequestedRegion': REGION, 'aws:RequestTag/app': 'other', 'aws:RequestTag/stage': 'dev' })).not.toBe('Allow');
  });
  it('stays within the IAM inline policy size limit for a role (10,240 characters)', () => {
    expect(JSON.stringify(execPolicy).length).toBeLessThan(10_240);
  });
});
