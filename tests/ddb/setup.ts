import { DynamoDBClient } from '@aws-sdk/client-dynamodb';
import { DynamoDBDocumentClient } from '@aws-sdk/lib-dynamodb';
import { DynamoRepository } from '../../src/repositories/dynamodb.js';
import type { Repository } from '../../src/repositories/types.js';

/**
 * When MONLUME_TEST_DYNAMODB_ENDPOINT is set the entire test suite (`harness()` default repository) runs against a
 * DynamoDB-compatible endpoint: DynamoDB Local (docker compose up) or moto's DynamoDB server (scripts/ddb-test.sh).
 * Tables are created by tests/ddb/global-setup.ts. Without the variable, the in-memory fake is used.
 */
export const DDB_ENDPOINT = process.env.MONLUME_TEST_DYNAMODB_ENDPOINT;
export const DATA_TABLE = 'monlume-test-data';
export const OPS_TABLE = 'monlume-test-ops';

export function dynamoClient(): DynamoDBDocumentClient {
  return DynamoDBDocumentClient.from(
    new DynamoDBClient({ region: 'ap-south-1', ...(DDB_ENDPOINT ? { endpoint: DDB_ENDPOINT } : {}), credentials: { accessKeyId: 'test', secretAccessKey: 'test' } }),
    { marshallOptions: { removeUndefinedValues: true } },
  );
}

let shared: DynamoRepository | undefined;
export function testRepository(): Repository | null {
  if (!DDB_ENDPOINT) return null;
  shared ??= new DynamoRepository(dynamoClient(), { data: DATA_TABLE, ops: OPS_TABLE });
  return shared;
}
