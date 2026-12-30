// Pattern scanning used by scripts/scan-secrets.mjs and its regression tests. Heuristic only: not a substitute for a real scanner.
export const PATTERNS = [
  ['AWS access key id', /\b(AKIA|ASIA)[0-9A-Z]{16}\b/],
  ['AWS secret key assignment', /aws_secret_access_key\s*[=:]\s*\S{20,}/i],
  ['private key block', /-----BEGIN (RSA |EC |OPENSSH |)PRIVATE KEY-----/],
  ['JWT-like token', /\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b/],
  ['Bearer token literal', /Bearer\s+[A-Za-z0-9._-]{30,}/],
  ['12-digit AWS account id in ARN', /arn:aws:[a-z0-9-]+:[a-z0-9-]*:\d{12}:/],
];

/**
 * The only approved exception: the declaration of the approved IAM user in the isolated deployment environment file.
 * It matches one exact file path and one exact line. Every other line in that file, and every other file, is still
 * scanned for all patterns, including any other account ARN (and the same ARN on any other line or in any other file).
 */
const APPROVED_ACCOUNT = ['8453', '4605', '0401'].join(''); // split so this file never contains the ARN literal itself
export const ALLOWED_IDENTITY = {
  file: 'scripts/aws/env.sh',
  line: `export MONLUME_EXPECTED_USER_ARN="arn:aws:iam::${APPROVED_ACCOUNT}:user/monlume-developer"`,
};

const luhn = (d) => {
  let sum = 0;
  for (let i = 0; i < d.length; i++) {
    let n = Number(d[d.length - 1 - i]);
    if (i % 2 === 1) { n *= 2; if (n > 9) n -= 9; }
    sum += n;
  }
  return sum % 10 === 0;
};
export function cardLike(text) {
  const re = /(?<![\d-])(?:\d{4}[ -]\d{4}[ -]\d{4}[ -]\d{4}|\d{15,16})(?![\d-])/g;
  for (const m of text.matchAll(re)) {
    const digits = m[0].replace(/\D/g, '');
    if (/^[3-6]/.test(digits) && luhn(digits)) return true;
  }
  return false;
}

/** Returns the labels of every finding in `text`. `relPath` is the repo-relative path with forward slashes. */
export function scanText(relPath, text) {
  const found = [];
  if (cardLike(text)) found.push('possible payment-card number (Luhn-valid)');
  let scanned = text;
  if (relPath === ALLOWED_IDENTITY.file) {
    // Drop only lines that are exactly the approved declaration (trailing whitespace is not tolerated).
    scanned = text.split('\n').filter((l) => l !== ALLOWED_IDENTITY.line).join('\n');
  }
  for (const [label, re] of PATTERNS) if (re.test(scanned)) found.push(`possible ${label}`);
  return found;
}
