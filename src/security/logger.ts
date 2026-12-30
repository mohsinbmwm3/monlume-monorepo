/**
 * Structured logging restricted to an allowlist of operational fields. There is deliberately
 * no API to log arbitrary objects, request bodies, headers, tokens, or financial values.
 */
export interface LogEvent {
  requestId: string;
  route: string; // route template, never the raw path
  status: number;
  resultClass: '2xx' | '3xx' | '4xx' | '5xx';
  durationMs: number;
  errorCode?: string;
  mutationCount?: number;
  changeCount?: number;
}

export interface JobLogEvent {
  job: string;
  due: number;
  completed: number;
  retried: number;
  failedPermanently: number;
}
const JOB_ALLOWED: ReadonlySet<string> = new Set(['job', 'due', 'completed', 'retried', 'failedPermanently']);

const ALLOWED: ReadonlySet<string> = new Set([
  'requestId', 'route', 'status', 'resultClass', 'durationMs', 'errorCode', 'mutationCount', 'changeCount',
]);

export type LogSink = (line: string) => void;

export function sanitizeLogEvent(event: LogEvent): Record<string, string | number> {
  const out: Record<string, string | number> = {};
  for (const [k, v] of Object.entries(event)) {
    if (!ALLOWED.has(k)) continue;
    if (typeof v === 'number' && Number.isFinite(v)) out[k] = v;
    else if (typeof v === 'string') out[k] = v.slice(0, 64).replace(/[^A-Za-z0-9 _/.:-]/g, '_');
  }
  return out;
}

export function createLogger(sink: LogSink) {
  return {
    /** Background job counters only: no subjects, no error messages. */
    job(event: JobLogEvent): void {
      const out: Record<string, string | number> = {};
      for (const [k, v] of Object.entries(event)) if (JOB_ALLOWED.has(k) && (typeof v === 'number' || typeof v === 'string')) out[k] = typeof v === 'string' ? v.slice(0, 40).replace(/[^A-Za-z0-9_.-]/g, '_') : v;
      sink(JSON.stringify({ level: event.failedPermanently > 0 ? 'error' : 'info', msg: 'job', ...out }));
    },
    request(event: LogEvent): void {
      sink(JSON.stringify({ level: 'info', msg: 'request', ...sanitizeLogEvent(event) }));
    },
    failure(requestId: string, route: string): void {
      // Never include error messages/stacks: they may embed user data.
      sink(JSON.stringify({ level: 'error', msg: 'unhandled', ...sanitizeLogEvent({ requestId, route, status: 500, resultClass: '5xx', durationMs: 0 }) }));
    },
  };
}
export type Logger = ReturnType<typeof createLogger>;
