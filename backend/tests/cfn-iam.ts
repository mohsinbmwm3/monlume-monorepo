import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parse } from 'yaml';

/** Test helpers: resolves the CloudFormation intrinsics used in this repo and evaluates IAM policy statements. */
export const root = join(dirname(fileURLToPath(import.meta.url)), '..');
export const read = (p: string) => readFileSync(join(root, p), 'utf8');

// ---------------------------------------------------------------- CloudFormation helpers
export const ACCOUNT = '845346050401';
export const REGION = 'us-east-1';
export const STACK = 'monlume-dev';
export const BUCKET_ARN = `arn:aws:s3:::${STACK}-artifacts-${ACCOUNT}-${REGION}`;
export const EXEC_ROLE = `arn:aws:iam::${ACCOUNT}:role/${STACK}-cfn-exec`;
export const BOUNDARY = `arn:aws:iam::${ACCOUNT}:policy/${STACK}-lambda-boundary`;
export const API_ROLE = `arn:aws:iam::${ACCOUNT}:role/${STACK}-api-role`;
export const PURGE_ROLE = `arn:aws:iam::${ACCOUNT}:role/${STACK}-purge-role`;
export const DEV_USER = `arn:aws:iam::${ACCOUNT}:user/monlume-developer`;

export const subVars: Record<string, string> = {
  'AWS::AccountId': ACCOUNT, 'AWS::Region': REGION, 'AWS::Partition': 'aws', AppStackName: STACK, DeveloperUserName: 'monlume-developer',
  UserPoolId: '', Stage: 'dev', 'ArtifactBucket.Arn': BUCKET_ARN,
  'DataTable.Arn': `arn:aws:dynamodb:${REGION}:${ACCOUNT}:table/monlume-dev-data`, 'OpsTable.Arn': `arn:aws:dynamodb:${REGION}:${ACCOUNT}:table/monlume-dev-ops`,
  'ApiLogGroup.Arn': `arn:aws:logs:${REGION}:${ACCOUNT}:log-group:/monlume/dev/api-lambda`,
  'PurgeLogGroup.Arn': `arn:aws:logs:${REGION}:${ACCOUNT}:log-group:/monlume/dev/purge-worker`,
  CursorKeyParameterName: '/monlume/dev/cursor-signing-key',
};
export const refs: Record<string, string> = { LambdaRoleBoundary: BOUNDARY, 'AWS::Region': REGION, 'AWS::NoValue': '__NOVALUE__', ApprovedChangeSetName: 'NOT-APPROVED', DeveloperUserName: 'monlume-developer', RoleBoundaryArn: BOUNDARY };
export const getAtts: Record<string, string> = {
  'ArtifactBucket.Arn': BUCKET_ARN, 'CloudFormationExecutionRole.Arn': EXEC_ROLE,
  'DataTable.Arn': `arn:aws:dynamodb:${REGION}:${ACCOUNT}:table/monlume-dev-data`, 'OpsTable.Arn': `arn:aws:dynamodb:${REGION}:${ACCOUNT}:table/monlume-dev-ops`,
};
export const conditions: Record<string, boolean> = { HasPoolId: false, ExecuteAllowed: false, DeleteAllowed: false, IsProd: false, UseReservedConcurrency: false };

export type Tagged = { __tag: string; v: any };
export const tag = (name: string, collection?: 'seq') => ({ tag: name, ...(collection ? { collection } : {}), resolve: (v: any) => ({ __tag: name, v: typeof v?.toJSON === 'function' ? v.toJSON() : v }) as Tagged });
export const tags = [tag('!Sub'), tag('!Ref'), tag('!GetAtt'), tag('!If', 'seq'), tag('!Equals', 'seq'), tag('!Not', 'seq')] as any[];
export const load = (p: string) => parse(read(p), { logLevel: 'error', customTags: tags, schema: 'core' } as any) as any;

export function resolve(x: any): any {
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
export type Stmt = { Effect: 'Allow' | 'Deny'; Action?: string | string[]; Resource?: string | string[]; Condition?: Record<string, Record<string, string | string[]>> };
export type Ctx = Record<string, string>;
export const arr = <T>(v: T | T[] | undefined): T[] => (v === undefined ? [] : Array.isArray(v) ? v : [v]);
export const glob = (pattern: string, value: string, ci = false) => new RegExp(`^${pattern.replace(/[.+^${}()|[\]\\]/g, '\\$&').replace(/\*/g, '.*').replace(/\?/g, '.')}$`, ci ? 'i' : '').test(value);
export function condOk(c: Stmt['Condition'], ctx: Ctx): boolean {
  if (!c) return true;
  for (const [op, keys] of Object.entries(c)) {
    for (const [key, want] of Object.entries(keys)) {
      const have = Object.entries(ctx).find(([k]) => k.toLowerCase() === key.toLowerCase())?.[1];
      if (op === 'Null') { if ((have === undefined) !== (String(arr(want)[0]) === 'true')) return false; continue; }
      const ifExists = op.endsWith('IfExists');
      if (have === undefined) { if (ifExists) continue; if (op === 'Bool' && arr(want)[0] === 'false') continue; return false; }
      const base = op.replace('IfExists', '');
      const ok = arr(want).some((w) => (base === 'StringEquals' || base === 'ArnEquals' ? have === String(w) : base === 'ArnLike' || base === 'StringLike' ? glob(String(w), have) : base === 'Bool' ? have === String(w) : (() => { throw new Error(`operator ${op}`); })()));
      if (!ok) return false;
    }
  }
  return true;
}
export function evaluate(statements: Stmt[], action: string, resource: string, ctx: Ctx = {}): 'Allow' | 'Deny' | 'ImplicitDeny' {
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
