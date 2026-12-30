import type { Repository } from '../repositories/types.js';

/**
 * Account lifecycle. Freeze is immediate and enforced by the backend on every request, so a
 * still-valid (stateless) access token cannot read or write after a deletion request.
 * Purge removes financial data, change history and idempotency rows; only a minimal,
 * non-financial "deleted" marker (keyed by subject) is kept so a stale token can never
 * silently recreate the account.
 */
export async function requestDeletion(repo: Repository, subject: string, now: Date): Promise<void> {
  await repo.setStatus(subject, 'deletion_pending', now.toISOString());
}

export async function purgeAccount(repo: Repository, subject: string, now: Date): Promise<void> {
  await repo.purgeTenant(subject, now.toISOString());
}
