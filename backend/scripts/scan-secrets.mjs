// Minimal secret/PII pattern scan over tracked-style files. Heuristic only: not a substitute for a real scanner.
import { readdirSync, readFileSync, statSync } from 'node:fs';
import { join } from 'node:path';

const SKIP = new Set(['node_modules', '.git', 'dist', 'coverage', '.aws-sam', 'package-lock.json']);
const PATTERNS = [
  ['AWS access key id', /\b(AKIA|ASIA)[0-9A-Z]{16}\b/],
  ['AWS secret key assignment', /aws_secret_access_key\s*[=:]\s*\S{20,}/i],
  ['private key block', /-----BEGIN (RSA |EC |OPENSSH |)PRIVATE KEY-----/],
  ['JWT-like token', /\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b/],
  ['Bearer token literal', /Bearer\s+[A-Za-z0-9._-]{30,}/],
  ['12-digit AWS account id in ARN', /arn:aws:[a-z0-9-]+:[a-z0-9-]*:\d{12}:/],
];
function luhn(d) {
  let sum = 0;
  for (let i = 0; i < d.length; i++) {
    let n = Number(d[d.length - 1 - i]);
    if (i % 2 === 1) { n *= 2; if (n > 9) n -= 9; }
    sum += n;
  }
  return sum % 10 === 0;
}
function cardLike(text) {
  const re = /(?<![\d-])(?:\d{4}[ -]\d{4}[ -]\d{4}[ -]\d{4}|\d{15,16})(?![\d-])/g;
  for (const m of text.matchAll(re)) {
    const digits = m[0].replace(/\D/g, '');
    if (/^[3-6]/.test(digits) && luhn(digits)) return true;
  }
  return false;
}
let findings = 0;
function walk(dir) {
  for (const name of readdirSync(dir)) {
    if (SKIP.has(name)) continue;
    const p = join(dir, name);
    const st = statSync(p);
    if (st.isDirectory()) walk(p);
    else if (st.size < 1_000_000 && !/\.(png|jpg|ico)$/.test(name)) {
      const text = readFileSync(p, 'utf8');
      if (name === 'scan-secrets.mjs') continue;
      if (cardLike(text)) { findings++; console.error(`${p}: possible payment-card number (Luhn-valid)`); }
      for (const [label, re] of PATTERNS) {
        const m = re.exec(text);
        if (m) {
          findings++;
          console.error(`${p}: possible ${label}`);
        }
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
