import { randomUUID } from 'node:crypto';
import type { APIGatewayProxyEventV2, APIGatewayProxyStructuredResultV2 } from 'aws-lambda';
import { z } from 'zod';
import { SCOPE_READ, SCOPE_WRITE, authContextFromEvent, requireRecentAuth, requireScope, type AuthContext } from '../auth/context.js';
import type { AppConfig } from '../config/index.js';
import { buildChargesAudit, buildOverview } from '../domain/overview.js';
import { SUPPORTED_CURRENCIES } from '../domain/money.js';
import type { RateLimiter, Repository } from '../repositories/types.js';
import type { Logger } from '../security/logger.js';
import { applyMutation } from '../sync/engine.js';
import { requestDeletion } from '../sync/lifecycle.js';
import { pullChanges } from '../sync/pull.js';
import { SCHEMA_VERSION, pushRequestSchema } from '../sync/schemas.js';
import { ApiError, Errors } from './errors.js';
import { errorResponse, jsonResponse, parseWith, readBody } from './http.js';

export interface Deps {
  config: AppConfig;
  repo: Repository;
  limiter: RateLimiter;
  logger: Logger;
  now: () => Date;
}

interface RouteCtx {
  deps: Deps;
  auth: AuthContext;
  event: APIGatewayProxyEventV2;
  requestId: string;
}
interface Route {
  method: string;
  path: string;
  /** null = public. */
  scope: string | null;
  hasBody?: boolean;
  allowFrozen?: boolean;
  handler: (c: RouteCtx) => Promise<{ status: number; body: unknown; counters?: { mutationCount?: number; changeCount?: number } }>;
}

const query = (e: APIGatewayProxyEventV2): Record<string, string> => ({ ...(e.queryStringParameters ?? {}) }) as Record<string, string>;

const isoDate = z.iso.date();
const pullQuery = z.strictObject({
  cursor: z.string().max(200).optional(),
  limit: z.string().regex(/^[0-9]{1,3}$/).optional(),
});
const auditQuery = z.strictObject({
  cardId: z.uuid().optional(),
  from: isoDate,
  to: isoDate,
  currency: z.enum(SUPPORTED_CURRENCIES).optional(),
});

const CAPABILITIES = { sync: true, overview: true, auditCharges: true, planPreview: false, accountExport: false, accountDeletion: true } as const;

const routes: Route[] = [
  {
    method: 'GET', path: '/health', scope: null,
    handler: () => Promise.resolve({ status: 200, body: { status: 'ok' } }),
  },
  {
    method: 'GET', path: '/v1/me', scope: SCOPE_READ,
    async handler({ deps, auth }) {
      const meta = (await deps.repo.getMeta(auth.subject))!;
      return {
        status: 200,
        body: {
          user: { userId: auth.subject, status: meta.status, createdAt: meta.createdAt },
          capabilities: CAPABILITIES,
          schemaVersion: SCHEMA_VERSION,
          supportedSchemaVersions: [SCHEMA_VERSION],
          limits: {
            maxMutationsPerBatch: deps.config.limits.maxMutationsPerBatch,
            maxRequestBytes: deps.config.limits.maxBodyBytes,
            maxPageSize: deps.config.limits.maxPageSize,
            maxRecords: deps.config.limits.maxRecordsPerTenant,
          },
        },
      };
    },
  },
  {
    method: 'POST', path: '/v1/sync/push', scope: SCOPE_WRITE, hasBody: true,
    async handler({ deps, auth, event }) {
      const body = parseWith(pushRequestSchema, readBody(event, deps.config.limits.maxBodyBytes, true));
      if (body.schemaVersion !== SCHEMA_VERSION) throw new ApiError(400, 'UNSUPPORTED_SCHEMA_VERSION', 'Unsupported schemaVersion');
      if (body.mutations.length > deps.config.limits.maxMutationsPerBatch) {
        throw new ApiError(400, 'VALIDATION_FAILED', 'Too many mutations in one batch', { issues: [{ path: 'mutations', code: 'too_big' }] });
      }
      const results = [];
      for (const raw of body.mutations) {
        results.push(await applyMutation(deps.repo, auth.subject, raw, { maxRecordsPerTenant: deps.config.limits.maxRecordsPerTenant, now: deps.now }));
      }
      const meta = await deps.repo.getMeta(auth.subject);
      return { status: 200, body: { schemaVersion: SCHEMA_VERSION, results, highWaterRevision: meta?.revision ?? 0 }, counters: { mutationCount: results.length } };
    },
  },
  {
    method: 'GET', path: '/v1/sync/pull', scope: SCOPE_READ,
    async handler({ deps, auth, event }) {
      const q = parseWith(pullQuery, query(event));
      const limit = q.limit === undefined ? deps.config.limits.maxPageSize : Number(q.limit);
      if (limit < 1 || limit > deps.config.limits.maxPageSize) throw Errors.validation([{ path: 'limit', code: 'out_of_range' }]);
      const res = await pullChanges(deps.repo, deps.config.cursorKey, auth.subject, q.cursor, limit);
      return { status: 200, body: res, counters: { changeCount: res.changes.length } };
    },
  },
  {
    method: 'GET', path: '/v1/overview', scope: SCOPE_READ,
    async handler({ deps, auth }) {
      const records = await deps.repo.listRecords(auth.subject);
      return { status: 200, body: buildOverview(records, deps.now()) };
    },
  },
  {
    method: 'GET', path: '/v1/audit/charges', scope: SCOPE_READ,
    async handler({ deps, auth, event }) {
      const q = parseWith(auditQuery, query(event));
      if (q.from > q.to) throw Errors.validation([{ path: 'from', code: 'after_to' }]);
      if (Date.parse(q.to) - Date.parse(q.from) > 366 * 86_400_000 * 5) throw Errors.validation([{ path: 'to', code: 'range_too_large' }]);
      const records = await deps.repo.listRecords(auth.subject);
      const b = buildChargesAudit(records, { cardId: q.cardId ?? null, from: q.from, to: q.to, currency: q.currency ?? 'INR' });
      const s = (n: bigint) => n.toString();
      return {
        status: 200,
        body: {
          schemaVersion: SCHEMA_VERSION, cardId: b.cardId, from: b.from, to: b.to, currency: b.currency,
          interestMinor: s(b.interestMinor), feesMinor: s(b.feesMinor), taxesMinor: s(b.taxesMinor),
          grossChargesMinor: s(b.grossChargesMinor), verifiedReversalsMinor: s(b.verifiedReversalsMinor),
          netChargesMinor: s(b.netChargesMinor), confirmedPaidMinor: s(b.confirmedPaidMinor),
          billedNotConfirmedPaidMinor: s(b.billedNotConfirmedPaidMinor), references: b.references, warnings: b.warnings,
        },
      };
    },
  },
  {
    method: 'POST', path: '/v1/plan/preview', scope: SCOPE_READ, hasBody: true,
    handler: () => Promise.reject(Errors.notImplemented('Plan preview is not implemented yet')),
  },
  {
    method: 'POST', path: '/v1/account/export', scope: SCOPE_WRITE, hasBody: true,
    handler: () => Promise.reject(Errors.notImplemented('Account export is not implemented yet')),
  },
  {
    method: 'DELETE', path: '/v1/account', scope: SCOPE_WRITE, allowFrozen: true,
    async handler({ deps, auth }) {
      requireRecentAuth(auth, deps.now(), deps.config.reauthMaxAgeSeconds);
      await requestDeletion(deps.repo, auth.subject, deps.now());
      return {
        status: 202,
        body: { status: 'deletion_pending', accessFrozen: true, message: 'Access is frozen. Data cleanup is queued; backups expire per the retention policy.' },
      };
    },
  },
];

function sanitizeRequestId(id: string | undefined): string {
  return id !== undefined && /^[A-Za-z0-9._=-]{1,64}$/.test(id) ? id : randomUUID();
}

const resultClass = (s: number) => (s >= 500 ? '5xx' : s >= 400 ? '4xx' : s >= 300 ? '3xx' : '2xx') as '2xx' | '3xx' | '4xx' | '5xx';

export function createApp(deps: Deps) {
  return async function handle(event: APIGatewayProxyEventV2): Promise<APIGatewayProxyStructuredResultV2> {
    const started = deps.now().getTime();
    const requestId = sanitizeRequestId(event.requestContext?.requestId);
    const method = event.requestContext?.http?.method ?? '';
    const stage = event.requestContext?.stage;
    let path = event.rawPath ?? '';
    // Named (non-$default) HTTP API stages prefix rawPath with "/<stage>"; routes are stage-relative.
    if (stage && stage !== '$default' && path.startsWith(`/${stage}/`)) path = path.slice(stage.length + 1);
    const route = routes.find((r) => r.method === method && r.path === path);
    const routeName = route ? `${route.method} ${route.path}` : 'unmatched';
    let response: APIGatewayProxyStructuredResultV2;
    let counters: { mutationCount?: number; changeCount?: number } | undefined;
    let errorCode: string | undefined;
    try {
      if (!route) throw Errors.notFound();
      let auth: AuthContext = { subject: '', scopes: new Set(), authTime: null };
      if (route.scope !== null) {
        auth = authContextFromEvent(event, deps.config, deps.now());
        requireScope(auth, route.scope);
        const window = Math.floor(deps.now().getTime() / 60_000).toString();
        if (!(await deps.limiter.allow(auth.subject, window, deps.config.limits.requestsPerMinutePerSubject))) {
          throw new ApiError(429, 'RATE_LIMITED', 'Too many requests');
        }
        let meta = await deps.repo.getMeta(auth.subject);
        meta ??= await deps.repo.createMeta(auth.subject, deps.now().toISOString());
        if (meta.status === 'deleted') throw new ApiError(403, 'ACCOUNT_DELETED', 'Account has been deleted');
        if (meta.status === 'deletion_pending' && route.allowFrozen !== true) throw new ApiError(403, 'ACCOUNT_FROZEN', 'Account is frozen pending deletion');
      }
      const out = await route.handler({ deps, auth, event, requestId });
      counters = out.counters;
      response = jsonResponse(out.status, out.body, requestId);
    } catch (e) {
      if (e instanceof ApiError) {
        errorCode = e.code;
        response = errorResponse(e, requestId);
      } else {
        errorCode = 'INTERNAL';
        deps.logger.failure(requestId, routeName);
        response = errorResponse(new ApiError(500, 'INTERNAL', 'Internal error'), requestId);
      }
    }
    deps.logger.request({
      requestId, route: routeName, status: response.statusCode ?? 500, resultClass: resultClass(response.statusCode ?? 500),
      durationMs: deps.now().getTime() - started, ...(errorCode ? { errorCode } : {}), ...(counters ?? {}),
    });
    return response;
  };
}
