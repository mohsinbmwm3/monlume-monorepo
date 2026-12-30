// Repository-wide secret scan. Reuses the backend scanner's patterns and its single approved exception.
// The exception is keyed on a backend-relative path, so files under backend/ are passed backend-relative and every
// other file is passed with a "../" prefix: only backend/scripts/aws/env.sh can ever match it, on its one exact line.
import { readdirSync, readFileSync, statSync } from 'node:fs';
import { join } from 'node:path';
import { scanText } from '../backend/scripts/secret-scan-lib.mjs';

const SKIP = new Set(['node_modules', '.git', 'dist', 'coverage', '.aws-sam', '.deploy', 'package-lock.json',
  'build', 'DerivedData', '.build', 'xcuserdata']);
let findings = 0;
function walk(dir) {
  for (const name of readdirSync(dir)) {
    if (SKIP.has(name)) continue;
    const p = join(dir, name);
    const st = statSync(p);
    if (st.isDirectory()) { walk(p); continue; }
    if (st.size >= 1_000_000 || /\.(png|jpg|jpeg|ico|pdf|zip)$/i.test(name)) continue;
    const rel = p.split('\\').join('/').replace(/^\.\//, '');
    const key = rel.startsWith('backend/') ? rel.slice('backend/'.length) : `../${rel}`;
    for (const label of scanText(key, readFileSync(p, 'utf8'))) { findings++; console.error(`${rel}: ${label}`); }
  }
}
walk('.');
if (findings > 0) { console.error(`secret scan: ${findings} finding(s)`); process.exit(1); }
console.log('secret scan: no findings (heuristic patterns only)');
