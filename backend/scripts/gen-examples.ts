/**
 * Generates docs/examples/*.json from the real application code with a fixed clock and
 * fictional seed data, so examples can never drift from behaviour (a test re-generates and diffs).
 */
import { mkdirSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { generateExamples } from '../tests/examples.js';

const out = join(dirname(fileURLToPath(import.meta.url)), '..', 'docs', 'examples');
mkdirSync(out, { recursive: true });
for (const [name, value] of Object.entries(await generateExamples())) {
  writeFileSync(join(out, name), `${JSON.stringify(value, null, 2)}\n`);
  console.log(`wrote docs/examples/${name}`);
}
