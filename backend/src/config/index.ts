export interface AppConfig {
  stage: 'local' | 'dev' | 'prod';
  issuer: string;
  clientId: string;
  /** Local synthetic identities only. Can never be true inside AWS Lambda. */
  localAuth: boolean;
  cursorKey: Uint8Array;
  limits: {
    maxBodyBytes: number;
    maxMutationsPerBatch: number;
    maxPageSize: number;
    maxRecordsPerTenant: number;
    requestsPerMinutePerSubject: number;
  };
  reauthMaxAgeSeconds: number;
}

export const DEFAULT_LIMITS = {
  maxBodyBytes: 128 * 1024,
  maxMutationsPerBatch: 25,
  maxPageSize: 100,
  maxRecordsPerTenant: 10_000,
  requestsPerMinutePerSubject: 120,
} as const;

export class ConfigError extends Error {}

/**
 * Hard production guard: local authentication bypass is refused whenever the code runs in
 * AWS Lambda, in a non-local stage, or when NODE_ENV=production.
 */
export function assertLocalAuthAllowed(env: Record<string, string | undefined>): void {
  if (env.AWS_LAMBDA_FUNCTION_NAME !== undefined || env.AWS_EXECUTION_ENV !== undefined) {
    throw new ConfigError('Local auth is forbidden in AWS Lambda');
  }
  if (env.NODE_ENV === 'production') throw new ConfigError('Local auth is forbidden when NODE_ENV=production');
  if (env.MONLUME_STAGE !== undefined && env.MONLUME_STAGE !== 'local') {
    throw new ConfigError('Local auth is forbidden outside stage "local"');
  }
}

export const LOCAL_ISSUER = 'https://local.invalid/monlume-local-pool';
export const LOCAL_CLIENT_ID = 'local-synthetic-client';

/** Deployed config: everything comes from the stack; nothing defaults to an insecure value. */
export function loadDeployedConfig(env: Record<string, string | undefined>, cursorKey: Uint8Array): AppConfig {
  if (env.MONLUME_LOCAL_AUTH !== undefined) throw new ConfigError('MONLUME_LOCAL_AUTH must not be set in a deployed stack');
  const issuer = env.COGNITO_ISSUER;
  const clientId = env.COGNITO_APP_CLIENT_ID;
  const stage = env.MONLUME_STAGE;
  if (!issuer?.startsWith('https://') || !clientId) throw new ConfigError('Missing Cognito configuration');
  if (stage !== 'dev' && stage !== 'prod') throw new ConfigError('Invalid stage');
  if (cursorKey.length < 32) throw new ConfigError('Cursor signing key too short');
  return { stage, issuer, clientId, localAuth: false, cursorKey, limits: { ...DEFAULT_LIMITS }, reauthMaxAgeSeconds: 300 };
}
