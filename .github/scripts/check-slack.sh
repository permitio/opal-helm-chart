#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
git check-ignore -q slack-previews/example.json
if [[ -n $(git ls-files -- ':(top,glob)**/slack-previews/**') ]]; then
  echo 'Remove committed Slack previews before pushing.' >&2
  exit 1
fi
version=$(jq -r '.packageManager | split("@")[1]' package.json)
run_pnpm() {
  npx --yes --ignore-scripts "pnpm@$version" "$@"
}
run_pnpm audit --audit-level=moderate
run_pnpm install --frozen-lockfile --ignore-scripts
run_pnpm exec tsc -p tsconfig.json
run_pnpm exec oxlint --deny-warnings ./*.ts
run_pnpm exec oxfmt --check ./*.ts
node --experimental-strip-types --test ./*.test.ts
