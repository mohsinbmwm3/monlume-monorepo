#!/usr/bin/env bash
# Gate run by changeset.sh. Every step must pass; nothing is created in AWS here.
# Runs from backend/. Requires Node 24.x, a clean committed tree on the deploy branch, and the full local verification.
set -euo pipefail
cd "$(dirname "$0")/../.."
node_v="$(node -p 'process.versions.node')"
case "$node_v" in 24.*) echo "node $node_v ok";; *) echo "ABORT: Node 24.x required, found $node_v" >&2; exit 1;; esac
branch="$(git rev-parse --abbrev-ref HEAD)"
[ "$branch" = "deploy/backend-dev-aws" ] || { echo "ABORT: on branch $branch, expected deploy/backend-dev-aws" >&2; exit 1; }
[ -z "$(git status --porcelain -- .)" ] || { echo "ABORT: uncommitted changes under backend/. Commit them: the reviewed artifact must match a commit." >&2; exit 1; }
echo "commit $(git rev-parse --short HEAD)"
npm ci --no-audit --no-fund
npm run check                      # typecheck, lint, all tests (including authorization inventory and deployment guardrails), secret scan
npm run build                      # both Lambda bundles; fails if local or test code leaks in
npm audit --audit-level=high       # dependency vulnerabilities (high or critical fail the gate)
sam validate --lint --template-file template.yaml
if command -v cfn-lint >/dev/null; then cfn-lint template.yaml infra/bootstrap.yaml; else echo "cfn-lint not installed: skipped (sam validate --lint already ran the same rules)"; fi
echo "verification gate passed"
