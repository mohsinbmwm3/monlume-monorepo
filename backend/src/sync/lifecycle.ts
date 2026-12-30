import type { Repository } from '../repositories/types.js';

/**
 * Account lifecycle. Freeze is immediate and enforced by the backend on every request, so a still-valid
 * (stateless) access token cannot read or write after a deletion request. The purge itself is executed
 * by the purge worker (see `runPurgeCycle`), never inline in an API request.
 */
export async function requestDeletion(repo: Repository, subject: string, now: Date): Promise<void> {
  await repo.scheduleAccountDeletion(subject, now.toISOString());
}

export async function requestCloudWipe(repo: Repository, subject: string, now: Date): Promise<void> {
  await repo.scheduleCloudWipe(subject, now.toISOString());
}

export interface PurgeSummary {
  due: number;
  completed: number;
  retried: number;
  /** Jobs that exhausted their retries and now need an operator. */
  failedPermanently: number;
}

export const PURGE_MAX_ATTEMPTS = 8;
const BASE_DELAY_MS = 5 * 60_000;
const MAX_DELAY_MS = 6 * 3_600_000;

export const backoffMs = (attempts: number): number => Math.min(BASE_DELAY_MS * 2 ** Math.max(attempts - 1, 0), MAX_DELAY_MS);

/**
 * One scheduled pass of the purge worker. Safe to run concurrently and repeatedly: purge steps are
 * idempotent and resumable. Failures are retried with exponential backoff (5 min doubling to 6 h) up to
 * `maxAttempts`; only the error class name is stored (never messages, which might contain user data).
 */
export async function runPurgeCycle(
  repo: Repository,
  now: Date,
  opts: { maxJobs?: number; maxAttempts?: number } = {},
): Promise<PurgeSummary> {
  const maxAttempts = opts.maxAttempts ?? PURGE_MAX_ATTEMPTS;
  const nowIso = now.toISOString();
  const subjects = await repo.listDuePurges(nowIso, opts.maxJobs ?? 25);
  const summary: PurgeSummary = { due: subjects.length, completed: 0, retried: 0, failedPermanently: 0 };
  for (const subject of subjects) {
    const meta = await repo.getMeta(subject);
    const job = meta?.purge;
    if (!meta || !job || job.failed) continue;
    try {
      if (job.kind === 'account') await repo.purgeAccount(subject, nowIso);
      else await repo.wipeCloudData(subject, nowIso);
      summary.completed++;
    } catch (e) {
      const attempts = job.attempts + 1;
      const failed = attempts >= maxAttempts;
      await repo.recordPurgeAttempt(subject, { attempts, nextAttemptAt: new Date(now.getTime() + backoffMs(attempts)).toISOString(), failed, lastErrorClass: e instanceof Error ? e.name.slice(0, 40) : 'unknown' }, nowIso);
      if (failed) summary.failedPermanently++;
      else summary.retried++;
    }
  }
  return summary;
}
