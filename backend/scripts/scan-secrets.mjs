// Minimal secret/PII pattern scan over tracked-style files. Heuristic only: not a substitute for a real scanner.
import { readdirSync, readFileSync, statSync } from 'node:fs';
import { join } from 'node:path';
import { scanText } from './secret-scan-lib.mjs';

const SKIP = new Set(['node_modules', '.git', 'dist', 'coverage', '.aws-sam', '.deploy', 'package-lock.json']);
const SELF = new Set(); // the scanner and its library are scanned like any other file
let findings = 0;
function walk(dir) {
  for (const name of readdirSync(dir)) {
    if (SKIP.has(name)) continue;
    const p = join(dir, name);
    const st = statSync(p);
    if (st.isDirectory()) walk(p);
    else if (st.size < 1_000_000 && !/\.(png|jpg|ico)$/.test(name) && !SELF.has(name)) {
      const rel = p.split('\\').join('/').replace(/^\.\//, '');
      for (const label of scanText(rel, readFileSync(p, 'utf8'))) {
        findings++;
        console.error(`${rel}: ${label}`);
      }
    }
  }
}
walk('.');
if (findings > 0) {
  console.error(`secret scan: ${findings} finding(s)`);
  process.exit(1);
}
console.log('secret scan: no findings (heuristic patterns only)');
