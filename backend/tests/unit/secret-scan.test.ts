import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';

const root = join(dirname(fileURLToPath(import.meta.url)), '..', '..');
const { scanText, ALLOWED_IDENTITY } = (await import(/* @vite-ignore */ join(root, 'scripts', 'secret-scan-lib.mjs'))) as {
  scanText: (path: string, text: string) => string[];
  ALLOWED_IDENTITY: { file: string; line: string };
};
const ENV = 'scripts/aws/env.sh';
const acct = ['8453', '4605', '0401'].join('');
const other = ['1111', '2222', '3333'].join('');
const arn = (a: string, rest = 'user/monlume-developer') => `arn:aws:iam::${a}:${rest}`;

describe('secret scan: approved identity exception', () => {
  it('the real env.sh passes', () => {
    expect(scanText(ENV, readFileSync(join(root, ENV), 'utf8'))).toEqual([]);
  });
  it('the exception is exactly the identity declaration line in env.sh', () => {
    expect(ALLOWED_IDENTITY.file).toBe(ENV);
    expect(ALLOWED_IDENTITY.line).toBe(`export MONLUME_EXPECTED_USER_ARN="${arn(acct)}"`);
    expect(scanText(ENV, `#!/bin/bash\n${ALLOWED_IDENTITY.line}\nexport X=1\n`)).toEqual([]);
  });
  it('the same ARN anywhere else still fails', () => {
    expect(scanText('docs/NOTES.md', `approved: ${arn(acct)}`)).toContain('possible 12-digit AWS account id in ARN');
    expect(scanText('scripts/aws/other.sh', ALLOWED_IDENTITY.line)).toContain('possible 12-digit AWS account id in ARN');
    expect(scanText(ENV, `echo ${arn(acct)}`)).toContain('possible 12-digit AWS account id in ARN'); // other line in env.sh
    expect(scanText(ENV, `${ALLOWED_IDENTITY.line}  `)).toContain('possible 12-digit AWS account id in ARN'); // not exact
    expect(scanText(ENV, ALLOWED_IDENTITY.line.replace('export ', ''))).toContain('possible 12-digit AWS account id in ARN');
  });
  it('a different or additional account ARN in env.sh still fails', () => {
    expect(scanText(ENV, `${ALLOWED_IDENTITY.line}\nexport OTHER="${arn(other, 'role/x')}"`)).toContain('possible 12-digit AWS account id in ARN');
    expect(scanText(ENV, ALLOWED_IDENTITY.line.replace(acct, other))).toContain('possible 12-digit AWS account id in ARN');
    expect(scanText(ENV, ALLOWED_IDENTITY.line.replace('user/monlume-developer', 'user/other'))).toContain('possible 12-digit AWS account id in ARN');
  });
  it('real secrets in env.sh still fail alongside the approved line', () => {
    const akia = ['AKIA', 'ABCDEFGHIJKLMNOP'].join('');
    const secretKey = `aws_secret_access_key = ${'x'.repeat(40)}`;
    const jwt = ['eyJhbGciOiJIUzI1NiJ9', 'eyJzdWIiOiIxMjM0NTY3ODkwIn0', 'abcdefghijklmnopqrstuvwxyz'].join('.');
    const pem = ['-----BEGIN', 'PRIVATE KEY-----'].join(' RSA ');
    for (const [text, label] of [
      [akia, 'AWS access key id'], [secretKey, 'AWS secret key assignment'], [jwt, 'JWT-like token'],
      [`Bearer ${'a'.repeat(40)}`, 'Bearer token literal'], [pem, 'private key block'],
    ] as const) {
      expect(scanText(ENV, `${ALLOWED_IDENTITY.line}\n${text}\n`), label).toContain(`possible ${label}`);
      expect(scanText('src/x.ts', text), label).toContain(`possible ${label}`);
    }
    expect(scanText(ENV, `${ALLOWED_IDENTITY.line}\ncard ${['4111', '1111', '1111', '1111'].join(' ')}`)).toContain('possible payment-card number (Luhn-valid)');
  });
  it('ordinary configuration lines are not flagged', () => {
    expect(scanText(ENV, `export MONLUME_EXPECTED_ACCOUNT="${acct}"\nexport AWS_PROFILE="monlume-dev"\n`)).toEqual([]);
  });
});
