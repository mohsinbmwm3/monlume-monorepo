import { randomUUID } from 'node:crypto';
import type { APIGatewayProxyEventV2, APIGatewayProxyStructuredResultV2 } from 'aws-lambda';
import { z } from 'zod';
import { SCOPE_ACCOUNT_DELETE, SCOPE_EXPORT, SCOPE_READ, SCOPE_WRITE, authContextFromEvent, requireRecentAuth, requireScope, type AuthContext } from '../auth/context.js';
import type { AppConfig } from '../config/index.js';
import { SUPPORTED_CURRENCIES } from '../domain/money.js';
import { buildChargesAudit, buildCostOfCredit, buildOverview, buildReconciliation } from '../domain/overview.js';
import type { RateLimiter, Repository, TenantMeta } from '../repositories/types.js';
import type { Logger } from '../security/logger.js';
import { applyMutation } from '../sync/engine.js';
import { EXPORTS_PER_DAY, createExport, exportPage } from '../sync/export.js';
import { requestCloudWipe, requestDeletion } from '../sync/lifecycle.js';
import { pullChanges } from '../sync/pull.js';
import { snapshotPage } from '../sync/snapshot.js';
import { CONSENT_VERSION, OPAQUE_ID_PATTERN, SCHEMA_VERSION, SUPPORTED_SCHEMA_VERSIONS, pushRequestSchema } from '../sync/schemas.js';
import { ApiError, Errors } from './errors.js';
import { errorResponse, jsonResponse, parseWith, readBody } from './http.js';

export interface Deps {
  config: AppConfig;
  repo: Repository;
  limiter: RateLimiter;
  logger: Logger;
  now: () => Date;
  newId?: () => string;
}

interface RouteCtx {
  deps: Deps;
  auth: AuthContext;
  meta: TenantMeta;
  event: APIGatewayProxyEventV2;
  params: Record<string, string>;
  requestId: string;
}
interface Route {
  method: string;
  path: string;
  /** null = public. */
  scope: string | null;
  /** Needs cloud sync to be enabled (opt-in) for this account. */
  requiresSync?: boolean;
  allowFrozen?: boolean;
  /** Needs a recent interactive sign-in (auth_time within the configured window). Enforced by the dispatcher. */
  recentAuth?: boolean;
  handler: (c: RouteCtx) => Promise<{ status: number; body: unknown; counters?: { mutationCount?: number; changeCount?: number } }>;
}

const query = (e: APIGatewayProxyEventV2): Record<string, string> => ({ ...(e.queryStringParameters ?? {}) }) as Record<string, string>;
const id = z.string().regex(OPAQUE_ID_PATTERN);
const isoDate = z.iso.date();
const pullQuery = z.strictObject({ cursor: z.string().max(200).optional(), limit: z.string().regex(/^[0-9]{1,3}$/).optional() });
const auditQuery = z.strictObject({ cardId: id.optional(), from: isoDate, to: isoDate, currency: z.enum(SUPPORTED_CURRENCIES).optional() });
const periodQuery = { cardId: id.optional(), from: isoDate.optional(), to: isoDate.optional() };
const reconQuery = z.strictObject(periodQuery);
const cocQuery = z.strictObject({ ...periodQuery, groupBy: z.enum(['month', 'quarter', 'year']).optional() });
const consentBody = z.strictObject({ state: z.enum(['enabled', 'disabled']), consentVersion: z.number().int().min(1).max(1000) });
const exportQuery = z.strictObject({ cursor: z.string().max(400).optional(), limit: z.string().regex(/^[0-9]{1,3}$/).optional() });

const CAPABILITIES = {
  localFirst: true, syncOptIn: true, sync: true, overview: true, auditCharges: true, reconciliation: true, costOfCredit: true,
  planPreview: false, accountExport: true, cloudDataDeletion: true, accountDeletion: true,
  // Clients must not send these to a server that doesn't list them: schemas are strict, so an older server would reject the record.
  bankTransactions: true, statementDetails: true,
} as const;

const dayKey = (d: Date) => d.toISOString().slice(0, 10);
const syncView = (m: TenantMeta) => ({ state: m.syncState, consentVersion: m.consentVersion, consentUpdatedAt: m.consentUpdatedAt, epoch: m.epoch, wipePending: m.purge?.kind === 'cloudData' });

function pageLimit(raw: string | undefined, max: number): number {
  const limit = raw === undefined ? max : Number(raw);
  if (limit < 1 || limit > max) throw Errors.validation([{ path: 'limit', code: 'out_of_range' }]);
  return limit;
}
function checkRange(q: { from?: string | undefined; to?: string | undefined }) {
  if (q.from !== undefined && q.to !== undefined && Math.abs(Date.parse(q.to) - Date.parse(q.from)) > 366 * 86_400_000 * 10) throw Errors.validation([{ path: 'to', code: 'range_too_large' }]);
}

const routes: Route[] = [
  { method: 'GET', path: '/health', scope: null, handler: () => Promise.resolve({ status: 200, body: { status: 'ok' } }) },
  {
    method: 'GET', path: '/v1/me', scope: SCOPE_READ,
    handler({ deps, auth, meta }) {
      return Promise.resolve({
        status: 200,
        body: {
          user: { userId: auth.subject, status: meta.status, createdAt: meta.createdAt },
          sync: { ...syncView(meta), requiredConsentVersion: CONSENT_VERSION },
          capabilities: CAPABILITIES,
          schemaVersion: SCHEMA_VERSION,
          supportedSchemaVersions: [...SUPPORTED_SCHEMA_VERSIONS],
          limits: { maxMutationsPerBatch: deps.config.limits.maxMutationsPerBatch, maxRequestBytes: deps.config.limits.maxBodyBytes, maxPageSize: deps.config.limits.maxPageSize, maxRecords: deps.config.limits.maxRecordsPerTenant },
        },
      });
    },
  },
  {
    method: 'PUT', path: '/v1/sync/consent', scope: SCOPE_WRITE,
    async handler({ deps, auth, meta, event }) {
      const body = parseWith(consentBody, readBody(event, deps.config.limits.maxBodyBytes, true));
      if (body.state === 'enabled') {
        if (meta.purge !== null) throw new ApiError(409, 'WIPE_IN_PROGRESS', 'Cloud data removal is in progress; try again shortly');
        if (body.consentVersion !== CONSENT_VERSION) throw new ApiError(400, 'CONSENT_VERSION_MISMATCH', 'Show the current consent text and resubmit', { requiredConsentVersion: CONSENT_VERSION });
      }
      await deps.repo.setConsent(auth.subject, body.state, body.consentVersion, deps.now().toISOString());
      const fresh = (await deps.repo.getMeta(auth.subject))!;
      return { status: 200, body: { sync: { ...syncView(fresh), requiredConsentVersion: CONSENT_VERSION } } };
    },
  },
  {
    method: 'DELETE', path: '/v1/sync/data', scope: SCOPE_WRITE, recentAuth: true,
    async handler({ deps, auth }) {
      await requestCloudWipe(deps.repo, auth.subject, deps.now());
      return { status: 202, body: { status: 'wipe_pending', syncDisabled: true, message: 'Sync is off. Cloud data removal is queued; your on-device data is untouched. Backups expire per the retention policy.' } };
    },
  },
  {
    method: 'POST', path: '/v1/sync/push', scope: SCOPE_WRITE, requiresSync: true,
    async handler({ deps, auth, event }) {
      const body = parseWith(pushRequestSchema, readBody(event, deps.config.limits.maxBodyBytes, true));
      if (!(SUPPORTED_SCHEMA_VERSIONS as readonly number[]).includes(body.schemaVersion)) {
        throw new ApiError(400, 'UNSUPPORTED_SCHEMA_VERSION', 'Unsupported schemaVersion', { supportedSchemaVersions: [...SUPPORTED_SCHEMA_VERSIONS] });
      }
      if (body.mutations.length > deps.config.limits.maxMutationsPerBatch) {
        throw new ApiError(400, 'VALIDATION_FAILED', 'Too many mutations in one batch', { issues: [{ path: 'mutations', code: 'too_big' }] });
      }
      const results = [];
      for (const raw of body.mutations) {
        results.push(await applyMutation(deps.repo, auth.subject, raw, { maxRecordsPerTenant: deps.config.limits.maxRecordsPerTenant, now: deps.now, allowDemo: deps.config.stage === 'local' }));
      }
      const meta = await deps.repo.getMeta(auth.subject);
      return { status: 200, body: { schemaVersion: SCHEMA_VERSION, results, highWaterRevision: meta?.revision ?? 0, epoch: meta?.epoch ?? 1 }, counters: { mutationCount: results.length } };
    },
  },
  {
    method: 'GET', path: '/v1/sync/pull', scope: SCOPE_READ, requiresSync: true,
    async handler({ deps, auth, event }) {
      const q = parseWith(pullQuery, query(event));
      const res = await pullChanges(deps.repo, deps.config.cursorKey, auth.subject, q.cursor, pageLimit(q.limit, deps.config.limits.maxPageSize));
      return { status: 200, body: res, counters: { changeCount: res.changes.length } };
    },
  },
  {
    method: 'GET', path: '/v1/sync/snapshot', scope: SCOPE_READ, requiresSync: true,
    async handler({ deps, auth, meta, event }) {
      const q = parseWith(exportQuery, query(event));
      return { status: 200, body: await snapshotPage(deps.repo, deps.config.cursorKey, auth.subject, meta, q.cursor, pageLimit(q.limit, deps.config.limits.maxPageSize)) };
    },
  },
  {
    method: 'GET', path: '/v1/overview', scope: SCOPE_READ, requiresSync: true,
    async handler({ deps, auth }) {
      return { status: 200, body: buildOverview(await deps.repo.listRecords(auth.subject), deps.now()) };
    },
  },
  {
    method: 'GET', path: '/v1/audit/charges', scope: SCOPE_READ, requiresSync: true,
    async handler({ deps, auth, event }) {
      const q = parseWith(auditQuery, query(event));
      if (q.from > q.to) throw Errors.validation([{ path: 'from', code: 'after_to' }]);
      checkRange(q);
      const b = buildChargesAudit(await deps.repo.listRecords(auth.subject), { cardId: q.cardId ?? null, from: q.from, to: q.to, currency: q.currency ?? 'INR' });
      const s = (n: bigint) => n.toString();
      return {
        status: 200,
        body: {
          schemaVersion: SCHEMA_VERSION, cardId: b.cardId, from: b.from, to: b.to, currency: b.currency,
          interestMinor: s(b.interestMinor), feesMinor: s(b.feesMinor), taxesMinor: s(b.taxesMinor), grossChargesMinor: s(b.grossChargesMinor),
          verifiedReversalsMinor: s(b.verifiedReversalsMinor), netChargesMinor: s(b.netChargesMinor), confirmedPaidMinor: s(b.confirmedPaidMinor),
          billedNotConfirmedPaidMinor: s(b.billedNotConfirmedPaidMinor), references: b.references, warnings: b.warnings,
        },
      };
    },
  },
  {
    method: 'GET', path: '/v1/reconciliation', scope: SCOPE_READ, requiresSync: true,
    async handler({ deps, auth, event }) {
      const q = parseWith(reconQuery, query(event));
      checkRange(q);
      return { status: 200, body: buildReconciliation(await deps.repo.listRecords(auth.subject), q) };
    },
  },
  {
    method: 'GET', path: '/v1/cost-of-credit', scope: SCOPE_READ, requiresSync: true,
    async handler({ deps, auth, event }) {
      const q = parseWith(cocQuery, query(event));
      checkRange(q);
      return { status: 200, body: buildCostOfCredit(await deps.repo.listRecords(auth.subject), { cardId: q.cardId, from: q.from, to: q.to, grouping: q.groupBy ?? 'month' }) };
    },
  },
  { method: 'POST', path: '/v1/plan/preview', scope: SCOPE_READ, handler: () => Promise.reject(Errors.notImplemented('Plan preview is not implemented yet')) },
  {
    method: 'POST', path: '/v1/account/export', scope: SCOPE_EXPORT, recentAuth: true,
    async handler({ deps, auth, meta }) {
      if (meta.purge !== null) throw new ApiError(409, 'WIPE_IN_PROGRESS', 'Cloud data removal is in progress');
      if (!(await deps.limiter.allow(auth.subject, `export-${dayKey(deps.now())}`, EXPORTS_PER_DAY, 2 * 86_400))) throw new ApiError(429, 'RATE_LIMITED', 'Export limit reached for today');
      const job = await createExport(deps.repo, auth.subject, meta, deps.now(), deps.newId ?? randomUUID);
      return { status: 201, body: { ...job, status: 'ready', downloadPath: `/v1/account/export/${job.exportId}` } };
    },
  },
  {
    method: 'GET', path: '/v1/account/export/{exportId}', scope: SCOPE_EXPORT,
    async handler({ deps, auth, meta, event, params }) {
      const q = parseWith(exportQuery, query(event));
      return { status: 200, body: await exportPage(deps.repo, deps.config.cursorKey, auth.subject, meta, params.exportId!, q.cursor, pageLimit(q.limit, deps.config.limits.maxPageSize), deps.now()) };
    },
  },
  {
    method: 'DELETE', path: '/v1/account', scope: SCOPE_ACCOUNT_DELETE, allowFrozen: true, recentAuth: true,
    async handler({ deps, auth }) {
      await requestDeletion(deps.repo, auth.subject, deps.now());
      return { status: 202, body: { status: 'deletion_pending', accessFrozen: true, message: 'Access is frozen. Data cleanup is queued and retried until it completes; backups expire per the retention policy.' } };
    },
  },
];

/** Authorization policy of every route, for the inventory test and the generated matrix (docs/AUTHORIZATION_MATRIX.md). */
export const ROUTE_POLICIES = routes.map((r) => ({ method: r.method, path: r.path, scope: r.scope, recentAuth: r.recentAuth === true, requiresSync: r.requiresSync === true, allowFrozen: r.allowFrozen === true }));

const compiled = routes.map((r) => ({ r, re: new RegExp(`^${r.path.replace(/\{(\w+)\}/g, '(?<$1>[A-Za-z0-9][A-Za-z0-9._:-]{0,63})')}$`) }));
function matchRoute(method: string, path: string): { route: Route; params: Record<string, string> } | null {
  for (const { r, re } of compiled) {
    if (r.method !== method) continue;
    const m = re.exec(path);
    if (m) return { route: r, params: { ...(m.groups ?? {}) } };
  }
  return null;
}

function sanitizeRequestId(rid: string | undefined): string {
  return rid !== undefined && /^[A-Za-z0-9._=-]{1,64}$/.test(rid) ? rid : randomUUID();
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
    const matched = matchRoute(method, path);
    const routeName = matched ? `${matched.route.method} ${matched.route.path}` : 'unmatched';
    let response: APIGatewayProxyStructuredResultV2;
    let counters: { mutationCount?: number; changeCount?: number } | undefined;
    let errorCode: string | undefined;
    try {
      if (!matched) throw Errors.notFound();
      const { route, params } = matched;
      let auth: AuthContext = { subject: '', scopes: new Set(), authTime: null };
      let meta: TenantMeta = undefined as unknown as TenantMeta;
      if (route.scope !== null) {
        auth = authContextFromEvent(event, deps.config, deps.now());
        requireScope(auth, route.scope);
        const window = Math.floor(deps.now().getTime() / 60_000).toString();
        if (!(await deps.limiter.allow(auth.subject, window, deps.config.limits.requestsPerMinutePerSubject))) throw new ApiError(429, 'RATE_LIMITED', 'Too many requests');
        meta = (await deps.repo.getMeta(auth.subject)) ?? (await deps.repo.createMeta(auth.subject, deps.now().toISOString()));
        if (meta.status === 'deleted') throw new ApiError(403, 'ACCOUNT_DELETED', 'Account has been deleted');
        if (meta.status === 'deletion_pending' && route.allowFrozen !== true) throw new ApiError(403, 'ACCOUNT_FROZEN', 'Account is frozen pending deletion');
        if (route.requiresSync === true && meta.syncState !== 'enabled') throw new ApiError(403, 'SYNC_NOT_ENABLED', 'Cloud sync is not enabled; the app works fully on-device without it');
      }
      if (route.recentAuth === true) requireRecentAuth(auth, deps.now(), deps.config.reauthMaxAgeSeconds);
      const out = await route.handler({ deps, auth, meta, event, params, requestId });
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
