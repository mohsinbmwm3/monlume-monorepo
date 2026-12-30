// Creates /monlume/dev/cursor-signing-key as an SSM SecureString holding a random 32 byte key (base64).
//
// Properties (enforced by tests/unit/cursor-key.test.ts):
//  - the key exists only in this process's memory: never printed, never written to disk, never in argv or env,
//    never in a log line; SDK request logging is not enabled
//  - the identity is verified with the SAME resolved credentials that perform the SSM calls
//  - an existing parameter is never overwritten (metadata lookup first, then Overwrite:false)
//  - any failure aborts without creating anything
import { randomBytes } from 'node:crypto';
import { pathToFileURL } from 'node:url';

const ACCOUNT = '845346050401';
const USER_NAME = 'monlume-developer';
const REGION = 'us-east-1';
const PROFILE = 'monlume-dev';
export const PARAMETER_NAME = '/monlume/dev/cursor-signing-key';
export const EXPECTED_ARN = `arn:aws:iam::${ACCOUNT}:user/${USER_NAME}`;

/** Only the class of an error is ever shown: SDK messages can echo request details. */
const describeError = (e) => `${e?.name ?? 'Error'}${e?.$metadata?.httpStatusCode ? ` (HTTP ${e.$metadata.httpStatusCode})` : ''}`;

/**
 * @param {{ sts: {send: Function}, ssm: {send: Function}, commands: {GetCallerIdentityCommand: any, DescribeParametersCommand: any, PutParameterCommand: any},
 *           log?: (line: string) => void, random?: (n: number) => Buffer }} deps
 * @returns {Promise<{status: 'created'|'exists'|'aborted'|'failed', reason?: string, version?: number}>}
 */
export async function createCursorKey({ sts, ssm, commands, log = console.log, random = randomBytes }) {
  const { GetCallerIdentityCommand, DescribeParametersCommand, PutParameterCommand } = commands;

  // 1. Identity, from the same credentials the SSM client uses.
  let who;
  try { who = await sts.send(new GetCallerIdentityCommand({})); } catch (e) { return { status: 'aborted', reason: `could not verify identity: ${describeError(e)}` }; }
  if (typeof who?.Arn !== 'string' || who.Arn.endsWith(':root') || who.Account !== ACCOUNT || who.Arn !== EXPECTED_ARN) {
    return { status: 'aborted', reason: 'identity is not the approved IAM user in the approved account' };
  }
  log(`identity ok: account ${who.Account}, ${who.Arn}, region ${REGION}`);

  // 2. Metadata lookup. A failure here must not fall through to creation.
  let existing;
  try {
    existing = await ssm.send(new DescribeParametersCommand({ ParameterFilters: [{ Key: 'Name', Option: 'Equals', Values: [PARAMETER_NAME] }], MaxResults: 10 }));
  } catch (e) { return { status: 'aborted', reason: `could not check whether the parameter exists: ${describeError(e)}` }; }
  if ((existing?.Parameters ?? []).some((p) => p.Name === PARAMETER_NAME)) {
    log(`exists already: ${PARAMETER_NAME} (not overwritten; rotation is a separate, deliberate step)`);
    return { status: 'exists' };
  }

  // 3. Generate and store. The base64 string lives only in this scope.
  const raw = random(32);
  const value = raw.toString('base64');
  raw.fill(0);
  try {
    const out = await ssm.send(new PutParameterCommand({ Name: PARAMETER_NAME, Type: 'SecureString', Value: value, Overwrite: false, Tier: 'Standard', Description: 'MonLume dev cursor signing key' }));
    log(`created: ${PARAMETER_NAME} (SecureString, version ${out?.Version ?? '?'}, value not displayed)`);
    return { status: 'created', version: out?.Version };
  } catch (e) {
    if (e?.name === 'ParameterAlreadyExists') {
      log(`exists already: ${PARAMETER_NAME} (created concurrently; not overwritten)`);
      return { status: 'exists' };
    }
    return { status: 'failed', reason: `could not create the parameter: ${describeError(e)}` };
  }
}

/** Environment isolation checks, run before any credential is resolved. */
export function checkEnvironment(env = process.env) {
  for (const v of ['AWS_ACCESS_KEY_ID', 'AWS_SECRET_ACCESS_KEY', 'AWS_SESSION_TOKEN', 'AWS_SECURITY_TOKEN', 'AWS_WEB_IDENTITY_TOKEN_FILE', 'AWS_ROLE_ARN']) {
    if (env[v]) return `${v} is set; use a clean shell (only the isolated profile may be used)`;
  }
  if (env.AWS_PROFILE !== PROFILE) return `AWS_PROFILE must be ${PROFILE}`;
  if (env.AWS_REGION !== REGION) return `AWS_REGION must be ${REGION}`;
  if (!env.AWS_CONFIG_FILE || !env.AWS_CONFIG_FILE.includes('/.aws-monlume/')) return 'AWS_CONFIG_FILE must point into ~/.aws-monlume (source scripts/aws/env.sh)';
  if (!env.AWS_SHARED_CREDENTIALS_FILE || !env.AWS_SHARED_CREDENTIALS_FILE.includes('/.aws-monlume/')) return 'AWS_SHARED_CREDENTIALS_FILE must point into ~/.aws-monlume (source scripts/aws/env.sh)';
  if (env.MONLUME_EXPECTED_ACCOUNT !== undefined && env.MONLUME_EXPECTED_ACCOUNT !== ACCOUNT) return 'MONLUME_EXPECTED_ACCOUNT disagrees with this script';
  if (env.MONLUME_EXPECTED_USER_ARN !== undefined && env.MONLUME_EXPECTED_USER_ARN !== EXPECTED_ARN) return 'MONLUME_EXPECTED_USER_ARN disagrees with this script';
  return null;
}

async function main() {
  const problem = checkEnvironment();
  if (problem) { console.error(`ABORT: ${problem}`); process.exit(1); }
  const [{ STSClient, GetCallerIdentityCommand }, { SSMClient, DescribeParametersCommand, PutParameterCommand }, { defaultProvider }] = await Promise.all([
    import('@aws-sdk/client-sts'), import('@aws-sdk/client-ssm'), import('@aws-sdk/credential-provider-node'),
  ]);
  // Resolve credentials once; both clients use exactly these, so the verified identity is the identity that writes.
  let credentials;
  try { credentials = await defaultProvider({ profile: PROFILE })(); } catch (e) {
    console.error(`ABORT: could not resolve credentials for profile ${PROFILE}: ${describeError(e)}. Run: aws login --profile ${PROFILE} (isolated env).`);
    process.exit(1);
  }
  const config = { region: REGION, credentials };
  const result = await createCursorKey({
    sts: new STSClient(config), ssm: new SSMClient(config),
    commands: { GetCallerIdentityCommand, DescribeParametersCommand, PutParameterCommand },
  });
  if (result.status === 'aborted' || result.status === 'failed') { console.error(`${result.status.toUpperCase()}: ${result.reason}`); process.exit(1); }
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) await main();
