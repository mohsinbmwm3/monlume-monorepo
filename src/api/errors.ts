export type ErrorCode =
  | 'BAD_REQUEST'
  | 'VALIDATION_FAILED'
  | 'UNSUPPORTED_MEDIA_TYPE'
  | 'PAYLOAD_TOO_LARGE'
  | 'UNSUPPORTED_SCHEMA_VERSION'
  | 'UNAUTHENTICATED'
  | 'FORBIDDEN'
  | 'INSUFFICIENT_SCOPE'
  | 'REAUTH_REQUIRED'
  | 'ACCOUNT_FROZEN'
  | 'ACCOUNT_DELETED'
  | 'NOT_FOUND'
  | 'VERSION_CONFLICT'
  | 'INVALID_CURSOR'
  | 'RESYNC_REQUIRED'
  | 'SYNC_NOT_ENABLED'
  | 'CONSENT_VERSION_MISMATCH'
  | 'WIPE_IN_PROGRESS'
  | 'EXPORT_EXPIRED'
  | 'RATE_LIMITED'
  | 'NOT_IMPLEMENTED'
  | 'INTERNAL';

/** Sanitized, client-safe error. `message` must never contain user data or internals. */
export class ApiError extends Error {
  constructor(
    public readonly status: number,
    public readonly code: ErrorCode,
    message: string,
    public readonly extra?: Record<string, unknown>,
  ) {
    super(message);
  }
}

export const Errors = {
  badRequest: (m = 'Malformed request') => new ApiError(400, 'BAD_REQUEST', m),
  validation: (issues: { path: string; code: string }[]) =>
    new ApiError(400, 'VALIDATION_FAILED', 'Request validation failed', { issues }),
  unauthenticated: () => new ApiError(401, 'UNAUTHENTICATED', 'Authentication required'),
  insufficientScope: () => new ApiError(403, 'INSUFFICIENT_SCOPE', 'Insufficient scope'),
  notFound: () => new ApiError(404, 'NOT_FOUND', 'Resource not found'),
  notImplemented: (m = 'Not implemented') => new ApiError(501, 'NOT_IMPLEMENTED', m),
};
