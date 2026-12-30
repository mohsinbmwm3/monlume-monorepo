import { DynamoDBClient } from '@aws-sdk/client-dynamodb';
import { DynamoDBDocumentClient } from '@aws-sdk/lib-dynamodb';
import { GetParameterCommand, SSMClient } from '@aws-sdk/client-ssm';
import type { APIGatewayProxyEventV2, APIGatewayProxyStructuredResultV2 } from 'aws-lambda';
import { createApp } from './api/app.js';
import { loadDeployedConfig } from './config/index.js';
import { DynamoRateLimiter, DynamoRepository } from './repositories/dynamodb.js';
import { createLogger } from './security/logger.js';

// Lambda entry point. This file never imports src/local/*, so the local-auth path cannot ship.
let app: ((e: APIGatewayProxyEventV2) => Promise<APIGatewayProxyStructuredResultV2>) | undefined;

async function init() {
  const name = process.env.CURSOR_KEY_PARAM;
  if (!name) throw new Error('CURSOR_KEY_PARAM missing');
  const p = await new SSMClient({}).send(new GetParameterCommand({ Name: name, WithDecryption: true }));
  const key = Buffer.from(p.Parameter?.Value ?? '', 'base64');
  const config = loadDeployedConfig(process.env, key);
  const db = DynamoDBDocumentClient.from(new DynamoDBClient({}), { marshallOptions: { removeUndefinedValues: true } });
  const now = () => new Date();
  const dataTable = process.env.DATA_TABLE;
  const opsTable = process.env.OPS_TABLE;
  if (!dataTable || !opsTable) throw new Error('Table configuration missing');
  return createApp({
    config,
    repo: new DynamoRepository(db, { data: dataTable, ops: opsTable }),
    limiter: new DynamoRateLimiter(db, opsTable, now),
    logger: createLogger((l) => process.stdout.write(`${l}\n`)),
    now,
  });
}

export async function handler(event: APIGatewayProxyEventV2): Promise<APIGatewayProxyStructuredResultV2> {
  app ??= await init();
  return app(event);
}
