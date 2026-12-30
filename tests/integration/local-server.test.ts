import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';

const root = join(dirname(fileURLToPath(import.meta.url)), '..', '..');

describe('local-only code cannot reach the deployed bundle', () => {
  it('the Lambda entry point never imports local/test code', () => {
    const imports = readFileSync(join(root, 'src', 'handler.ts'), 'utf8').split('\n').filter((l) => /^\s*(import|export)\b.*from/.test(l));
    expect(imports.length).toBeGreaterThan(3);
    expect(imports.join('\n')).not.toMatch(/local\/|identities|seed|tests\//);
  });
  it('production source outside src/local never references local identities or the local-auth flag', () => {
    const files = ['api/app.ts', 'auth/context.ts', 'handler.ts', 'sync/engine.ts'];
    for (const f of files) expect(readFileSync(join(root, 'src', f), 'utf8'), f).not.toMatch(/x-local-identity|LOCAL_IDENTITIES|MONLUME_LOCAL_AUTH=1/);
  });
});
