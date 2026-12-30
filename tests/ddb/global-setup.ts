import { CreateTableCommand, DeleteTableCommand, DynamoDBClient, UpdateTimeToLiveCommand } from '@aws-sdk/client-dynamodb';

const endpoint = process.env.MONLUME_TEST_DYNAMODB_ENDPOINT;
const keySchema = [{ AttributeName: 'PK', KeyType: 'HASH' as const }, { AttributeName: 'SK', KeyType: 'RANGE' as const }];
const attrs = [{ AttributeName: 'PK', AttributeType: 'S' as const }, { AttributeName: 'SK', AttributeType: 'S' as const }];

/** Creates the two tables exactly as template.yaml defines them (keys, GSI, TTL). Runs once per test run. */
export default async function setup() {
  if (!endpoint) return;
  const c = new DynamoDBClient({ region: 'ap-south-1', endpoint, credentials: { accessKeyId: 'test', secretAccessKey: 'test' } });
  for (const name of ['monlume-test-data', 'monlume-test-ops']) await c.send(new DeleteTableCommand({ TableName: name })).catch(() => undefined);
  await c.send(new CreateTableCommand({
    TableName: 'monlume-test-data', BillingMode: 'PAY_PER_REQUEST', KeySchema: keySchema,
    AttributeDefinitions: [...attrs, { AttributeName: 'GSI1PK', AttributeType: 'S' }, { AttributeName: 'GSI1SK', AttributeType: 'S' }],
    GlobalSecondaryIndexes: [{ IndexName: 'gsi1', KeySchema: [{ AttributeName: 'GSI1PK', KeyType: 'HASH' }, { AttributeName: 'GSI1SK', KeyType: 'RANGE' }], Projection: { ProjectionType: 'KEYS_ONLY' } }],
  }));
  await c.send(new CreateTableCommand({ TableName: 'monlume-test-ops', BillingMode: 'PAY_PER_REQUEST', KeySchema: keySchema, AttributeDefinitions: attrs }));
  await c.send(new UpdateTimeToLiveCommand({ TableName: 'monlume-test-ops', TimeToLiveSpecification: { AttributeName: 'ttl', Enabled: true } })).catch(() => undefined);
}
