#!/usr/bin/env bash
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"
scripts=.github/scripts
git check-ignore -q "$scripts/slack-previews/example.json"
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
run_pnpm exec tsc -p "$scripts"
run_pnpm exec oxlint -c "$scripts/.oxlintrc.json" --deny-warnings "$scripts"/*.ts
run_pnpm exec oxfmt --config "$scripts/.oxfmtrc.json" --check "$scripts"/*.ts
node --experimental-strip-types --test "$scripts"/*.test.ts
