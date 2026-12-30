import { defineConfig } from 'vitest/config';

export default defineConfig({
  test: {
    include: ['tests/**/*.test.ts'],
    environment: 'node',
    globalSetup: ['tests/ddb/global-setup.ts'],
    testTimeout: process.env.MONLUME_TEST_DYNAMODB_ENDPOINT ? 30_000 : 5_000,
    // DynamoDB-backed runs share two tables; keep files sequential so tenants never collide.
    fileParallelism: !process.env.MONLUME_TEST_DYNAMODB_ENDPOINT,
    coverage: { provider: 'v8', include: ['src/**/*.ts'], exclude: ['src/local/**'] },
  },
});
