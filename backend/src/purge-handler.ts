import { DynamoDBClient } from '@aws-sdk/client-dynamodb';
import { DynamoDBDocumentClient } from '@aws-sdk/lib-dynamodb';
import { DynamoRepository } from './repositories/dynamodb.js';
import { createLogger } from './security/logger.js';
import { runPurgeCycle } from './sync/lifecycle.js';

/**
 * Scheduled purge worker (EventBridge Scheduler, every 15 minutes). Handles account deletion and
 * "delete my cloud data" jobs. Never imports local/test code. Throws after processing when any job
 * has exhausted its retries so the Lambda Errors alarm fires.
 */
export async function handler(): Promise<{ due: number; completed: number; retried: number; failedPermanently: number }> {
  const dataTable = process.env.DATA_TABLE;
  const opsTable = process.env.OPS_TABLE;
  if (!dataTable || !opsTable) throw new Error('Table configuration missing');
  const db = DynamoDBDocumentClient.from(new DynamoDBClient({}), { marshallOptions: { removeUndefinedValues: true } });
  const summary = await runPurgeCycle(new DynamoRepository(db, { data: dataTable, ops: opsTable }), new Date());
  createLogger((l) => process.stdout.write(`${l}\n`)).job({ job: 'purge', ...summary });
  if (summary.failedPermanently > 0) throw new Error('purge jobs exhausted retries');
  return summary;
}
