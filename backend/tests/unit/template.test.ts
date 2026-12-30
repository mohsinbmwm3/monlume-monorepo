import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parse } from 'yaml';
import { describe, expect, it } from 'vitest';

const root = join(dirname(fileURLToPath(import.meta.url)), '..', '..');
const text = readFileSync(join(root, 'template.yaml'), 'utf8');
const tpl = parse(text, { logLevel: 'error', customTags: ['!Ref', '!Sub', '!GetAtt', '!If', '!Equals'].map((tag) => ({ tag, resolve: (v: unknown) => v, identify: () => false })) }) as any;

/** Static guardrails on the (undeployed) infrastructure proposal. These are not a substitute for `sam validate --lint`. */
describe('template.yaml guardrails', () => {
  const res = tpl.Resources as Record<string, any>;
  const ofType = (t: string) => Object.entries(res).filter(([, r]) => r.Type === t);

  it('uses the nodejs24.x runtime on ARM with exactly two functions: the API and the scheduled purge worker', () => {
    expect(tpl.Globals.Function.Runtime).toBe('nodejs24.x');
    expect(tpl.Globals.Function.Architectures).toEqual(['arm64']);
    expect(ofType('AWS::Serverless::Function').map(([n]) => n).sort()).toEqual(['ApiFunction', 'PurgeFunction']);
    const purge = res.PurgeFunction.Properties;
    expect(Object.values(purge.Events as Record<string, any>).map((e) => e.Type)).toEqual(['Schedule']); // not reachable over HTTP
    expect(JSON.stringify(res.PurgeFunctionRole.Properties.Policies)).not.toMatch(/ssm:|"\*"/);
    expect(res.ApiFunction.Metadata.BuildProperties.EntryPoints).toEqual(['src/handler.ts']);
    expect(res.PurgeFunction.Metadata.BuildProperties.EntryPoints).toEqual(['src/purge-handler.ts']);
  });
  it('has no local-auth flag, no Function URL, no VPC/NAT, no CORS, no wildcard IAM', () => {
    expect(JSON.stringify(res)).not.toMatch(/LOCAL_AUTH|LocalAuth/i);
    expect(JSON.stringify(res)).not.toMatch(/FunctionUrlConfig|AWS::Lambda::Url|VpcConfig|NatGateway|AWS::EC2::/);
    expect(res.HttpApi.Properties.CorsConfiguration).toBeUndefined();
    expect(JSON.stringify(res)).not.toMatch(/CorsConfiguration|Access-Control/i);
    const apiPolicies = res.ApiFunctionRole.Properties.Policies;
    for (const st of apiPolicies[0].PolicyDocument.Statement) {
      for (const a of [st.Action].flat()) expect(a).not.toBe('*');
      expect(JSON.stringify(st.Resource)).not.toMatch(/"\*"|:\*$/);
    }
    expect(JSON.stringify(apiPolicies)).not.toMatch(/dynamodb:(Scan|DeleteItem|\*)|ssm:\*/);
  });
  it('every route except GET /health requires the JWT authorizer with an explicit scope', () => {
    const events = res.ApiFunction.Properties.Events as Record<string, any>;
    for (const [name, e] of Object.entries(events)) {
      if (name === 'Health') {
        expect(e.Properties.Auth.Authorizer).toBe('NONE');
        continue;
      }
      expect(e.Properties.Auth.Authorizer, name).toBe('CognitoJwt');
      expect(e.Properties.Auth.AuthorizationScopes, name).toHaveLength(1);
    }
    expect(Object.keys(events)).toHaveLength(15);
    expect(res.HttpApi.Properties.Auth.DefaultAuthorizer).toBe('CognitoJwt');
  });
  it('Cognito client is public (no secret), code flow only, short-lived tokens, revocation on', () => {
    const c = res.UserPoolClient.Properties;
    expect(c.GenerateSecret).toBe(false);
    expect(c.AllowedOAuthFlows).toEqual(['code']);
    expect(c.AllowedOAuthScopes).toEqual(['openid', 'monlume/read', 'monlume/write', 'monlume/export', 'monlume/account-delete']);
    expect(c.EnableTokenRevocation).toBe(true);
    expect(c.PreventUserExistenceErrors).toBe('ENABLED');
    expect(c.TokenValidityUnits.AccessToken).toBe('minutes');
    expect(c.AccessTokenValidity).toBeLessThanOrEqual(10);
    expect(c.IdTokenValidity).toBeLessThanOrEqual(10);
    expect(c.RefreshTokenRotation).toEqual({ Feature: 'ENABLED', RetryGracePeriodSeconds: 10 });
    expect(c.AllowedOAuthFlows).not.toContain('implicit');
    // Rotation is incompatible with ALLOW_REFRESH_TOKEN_AUTH; refresh uses the OAuth token endpoint. No password/SRP flows.
    expect(c.ExplicitAuthFlows).toEqual([]);
    expect(res.UserPool.Properties.UserPoolTier).toBe('ESSENTIALS');
    expect(res.UserPool.Properties.AdminCreateUserConfig.AllowAdminCreateUserOnly).toBe(true); // invite-only, no self sign-up
  });
  it('data table: on-demand, encrypted, PITR, retained on stack deletion; ops table has TTL', () => {
    const d = res.DataTable;
    expect(d.DeletionPolicy).toBe('RetainExceptOnCreate'); // Retain, except when the creating operation itself rolls back
    expect(d.UpdateReplacePolicy).toBe('Retain');
    expect(d.Properties.BillingMode).toBe('PAY_PER_REQUEST');
    expect(d.Properties.SSESpecification.SSEEnabled).toBe(true);
    expect(d.Properties.PointInTimeRecoverySpecification.PointInTimeRecoveryEnabled).toBe(true);
    expect(d.Properties.GlobalSecondaryIndexes.map((g: any) => [g.IndexName, g.Projection.ProjectionType])).toEqual([['gsi1', 'KEYS_ONLY']]);
    expect(res.OpsTable.Properties.TimeToLiveSpecification).toEqual({ AttributeName: 'ttl', Enabled: true });
    expect(res.UserPool.DeletionPolicy).toBe('RetainExceptOnCreate');
    expect(res.UserPool.UpdateReplacePolicy).toBe('Retain');
  });
  it('throttles the gateway, bounds Lambda, caps retention, and defines alarms and a budget', () => {
    expect(res.HttpApi.Properties.DefaultRouteSettings.ThrottlingRateLimit).toBeLessThanOrEqual(50);
    expect(JSON.stringify(res.ApiFunction.Properties.ReservedConcurrentExecutions)).toContain('UseReservedConcurrency');
    expect(JSON.stringify(res.PurgeFunction.Properties.ReservedConcurrentExecutions)).toContain('UseReservedConcurrency');
    expect(tpl.Parameters.BudgetCurrency.AllowedValues).toEqual(['USD']);
    expect(tpl.Parameters.MonthlyBudget.Default).toBeLessThanOrEqual(25);
    expect(tpl.Globals.Function.Timeout).toBeLessThanOrEqual(15);
    expect(tpl.Globals.Function.MemorySize).toBe(512);
    expect(ofType('AWS::CloudWatch::Alarm').length).toBeGreaterThanOrEqual(4);
    expect(ofType('AWS::Budgets::Budget')).toHaveLength(1);
    for (const [, g] of ofType('AWS::Logs::LogGroup')) expect(g.Properties.RetentionInDays).toBeDefined();
  });
  it('access logs use allowlisted fields only (no IP, headers, query, body or auth data)', () => {
    const fmt: string = res.HttpApi.Properties.AccessLogSettings.Format;
    expect(fmt).not.toMatch(/sourceIp|requestHeader|queryString|requestBody|authorizer\.claims|identity|userAgent|path/i);
  });
  it('contains no hard-coded account ids, key material or emails', () => {
    expect(text).not.toMatch(/\b\d{12}\b/);
    expect(text).not.toMatch(/AKIA|BEGIN .*PRIVATE KEY|@[a-z0-9-]+\.[a-z]{2,}/i);
  });
});
