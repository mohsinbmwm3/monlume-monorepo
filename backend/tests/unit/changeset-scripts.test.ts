import { spawnSync } from 'node:child_process';
import { chmodSync, cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';

/** Runs the real changeset.sh and execute-changeset.sh against stubbed `aws` and `sam` commands. No AWS access. */
const root = join(dirname(fileURLToPath(import.meta.url)), '..', '..');
const ACCT = '845346050401';
const STUB_AWS = `#!/usr/bin/env bash
echo "$*" >> "$STUB_LOG"
name="$(cat "$STUB_DIR/name" 2>/dev/null)"
arn="arn:aws:cloudformation:us-east-1:${ACCT}:changeSet/$name/11111111-2222-3333-4444-555555555555"
case "$*" in
  "sts get-caller-identity"*) printf '%s\\t%s\\n' ${ACCT} "arn:aws:iam::${ACCT}:user/monlume-developer";;
  *"describe-stacks --stack-name monlume-dev-bootstrap"*) echo "bootstrap-output";;
  *"describe-stacks --stack-name monlume-dev "*StackStatus*) if [ "$STUB_STATUS" = NONE ]; then echo "An error occurred (ValidationError): Stack with id monlume-dev does not exist" >&2; exit 254; fi; echo "$STUB_STATUS";;
  *"describe-stacks"*) echo outputs;;
  *"get-bucket-versioning"*) echo Enabled;;
  *"head-object"*) echo '{"VersionId":"v1"}';;
  *"create-change-set"*) while [ $# -gt 0 ]; do [ "$1" = --change-set-name ] && printf '%s' "$2" > "$STUB_DIR/name"; shift; done;;
  *"wait change-set-create-complete"*) [ "$STUB_FAIL" = 1 ] && exit 255; exit 0;;
  *StatusReason*) printf 'FAILED\\tnot authorized: example reason\\n';;
  *"--query ChangeSetId"*) echo "$arn";;
  *"[StackName,Status,ExecutionStatus]"*) printf 'monlume-dev\\tCREATE_COMPLETE\\tAVAILABLE\\n';;
  *"--output json"*) printf '[\\n    ["Add","ApiFunction","AWS::Lambda::Function",%s]\\n]\\n' "\${STUB_REPL:-null}";;
esac
exit 0
`;
const STUB_SAM = `#!/usr/bin/env bash
while [ $# -gt 0 ]; do [ "$1" = --output-template-file ] && echo '{"Resources":{"F":{"Type":"AWS::Serverless::Function","Properties":{"CodeUri":"s3://bkt/k"}}}}' > "$2"; shift; done
exit 0
`;

function sandbox() {
  const base = mkdtempSync(join(tmpdir(), 'monlume-cs-'));
  const [repo, bin, home] = [join(base, 'repo'), join(base, 'bin'), join(base, 'home')];
  for (const d of [repo, bin, join(home, '.aws-monlume')]) mkdirSync(d, { recursive: true });
  writeFileSync(join(home, '.aws-monlume', 'config'), '[profile monlume-dev]\n');
  cpSync(join(root, 'scripts', 'aws'), join(repo, 'scripts', 'aws'), { recursive: true });
  writeFileSync(join(repo, 'scripts', 'aws', 'verify-before-changeset.sh'), 'exit 0\n'); // the gate has its own tests
  writeFileSync(join(repo, '.gitignore'), '.deploy/\n');
  for (const [n, t] of [['aws', STUB_AWS], ['sam', STUB_SAM]] as const) { writeFileSync(join(bin, n), t); chmodSync(join(bin, n), 0o755); }
  const log = join(base, 'aws.log');
  writeFileSync(log, '');
  const env = (over: Record<string, string>) => ({ PATH: `${bin}:${process.env.PATH ?? ''}`, HOME: home, STUB_LOG: log, STUB_DIR: base, STUB_STATUS: 'NONE', STUB_FAIL: '0', AWS_ALERT_EMAIL: 'a@example.com', MONLUME_BUDGET_USD: '10', ...over });
  for (const a of [['init', '-q'], ['add', '-A'], ['-c', 'user.name=t', '-c', 'user.email=t@example.com', 'commit', '-qm', 'x']]) expect(spawnSync('git', a, { cwd: repo, env: env({}) }).status).toBe(0);
  const run = (script: string, over: Record<string, string> = {}) => spawnSync('bash', [`scripts/aws/${script}`], { cwd: repo, env: env(over), encoding: 'utf8' });
  const review = () => {
    const f = existsSync(join(repo, '.deploy')) ? readdirSync(join(repo, '.deploy')).find((x) => x.startsWith('review-')) : undefined;
    return f ? (JSON.parse(readFileSync(join(repo, '.deploy', f), 'utf8')) as { changeSetArn: string; changesDigest: string }) : undefined;
  };
  return { run, review, log: () => readFileSync(log, 'utf8') };
}

describe('change set scripts end to end (stubbed AWS)', () => {
  it.each([['NONE', 'CREATE'], ['REVIEW_IN_PROGRESS', 'CREATE'], ['CREATE_COMPLETE', 'UPDATE'], ['UPDATE_COMPLETE', 'UPDATE']])('stack state %s requests a %s change set and never executes it', (status, type) => {
    const s = sandbox();
    const r = s.run('changeset.sh', { STUB_STATUS: status });
    expect(r.status, r.stderr).toBe(0);
    expect(s.log()).toContain(`--change-set-type ${type} `);
    expect(s.log()).not.toContain('execute-change-set');
  });
  it.each(['ROLLBACK_COMPLETE', 'CREATE_IN_PROGRESS', 'DELETE_FAILED'])('stack state %s aborts before creating a change set', (status) => {
    const s = sandbox();
    const r = s.run('changeset.sh', { STUB_STATUS: status });
    expect(r.status).not.toBe(0);
    expect(r.stderr).toContain(status);
    expect(s.log()).not.toContain('create-change-set');
  });
  it("prints AWS's reason when creation fails and writes no review manifest", () => {
    const s = sandbox();
    const r = s.run('changeset.sh', { STUB_FAIL: '1' });
    expect(r.status).not.toBe(0);
    expect(r.stderr).toContain('example reason');
    expect(s.review()).toBeUndefined();
  });
  it('the digest printed at review is accepted at execution, by exact ARN', () => {
    const s = sandbox();
    expect(s.run('changeset.sh').status).toBe(0);
    const m = s.review()!;
    const r = s.run('execute-changeset.sh', { STUB_STATUS: 'REVIEW_IN_PROGRESS', I_APPROVE_CHANGESET_ARN: m.changeSetArn, I_APPROVE_DIGEST: m.changesDigest });
    expect(r.status, r.stderr).toBe(0);
    expect(s.log()).toContain(`execute-change-set --change-set-name ${m.changeSetArn}`);
    expect(s.log()).toContain('wait stack-create-complete');
  });
  it('refuses to execute when the changes, digest or ARN differ from the review', () => {
    const s = sandbox();
    expect(s.run('changeset.sh').status).toBe(0);
    const m = s.review()!;
    const ok = { STUB_STATUS: 'REVIEW_IN_PROGRESS', I_APPROVE_CHANGESET_ARN: m.changeSetArn, I_APPROVE_DIGEST: m.changesDigest };
    for (const bad of [{ STUB_REPL: '"True"' }, { I_APPROVE_DIGEST: '0'.repeat(64) }, { I_APPROVE_CHANGESET_ARN: m.changeSetArn.replace('11111111', '99999999') }]) expect(s.run('execute-changeset.sh', { ...ok, ...bad }).status, JSON.stringify(bad)).not.toBe(0);
    expect(s.log()).not.toContain('execute-change-set');
  });
});
