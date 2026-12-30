// Verifies contracts/records/records.v1.json against the backend's own zod schemas (the wire-format authority):
// every record must parse, and parsing must not change it (no defaults added, nothing stripped). Run from backend/:
//   cd backend && npx tsx ../scripts/verify-record-fixtures.ts
import { readFileSync } from 'node:fs';
import { RECORD_SCHEMAS } from '../backend/src/sync/schemas.js';
import { canonicalJson } from '../backend/src/sync/canonical.js';

const fx = JSON.parse(readFileSync(new URL('../contracts/records/records.v1.json', import.meta.url), 'utf8')) as {
  records: { kind: keyof typeof RECORD_SCHEMAS; recordId: string; data: unknown }[];
};
let bad = 0;
const kinds = new Set<string>();
for (const r of fx.records) {
  kinds.add(r.kind);
  const p = RECORD_SCHEMAS[r.kind].safeParse(r.data);
  if (!p.success) { console.error(`REJECTED ${r.kind}/${r.recordId}:`, JSON.stringify(p.error.issues.map((i) => ({ path: i.path.join('.'), code: i.code })))); bad++; continue; }
  if (canonicalJson(p.data) !== canonicalJson(r.data)) { console.error(`NOT CANONICAL ${r.kind}/${r.recordId}\n  fixture: ${canonicalJson(r.data)}\n  parsed:  ${canonicalJson(p.data)}`); bad++; }
}
const missing = Object.keys(RECORD_SCHEMAS).filter((k) => !kinds.has(k));
if (missing.length) { console.error('kinds without a fixture:', missing.join(', ')); bad++; }
console.log(`${fx.records.length} records, ${kinds.size}/${Object.keys(RECORD_SCHEMAS).length} kinds, ${bad} problem(s)`);
process.exit(bad ? 1 : 0);
