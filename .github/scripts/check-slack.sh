#!/usr/bin/env bash
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"
scripts=.github/scripts
git check-ignore -q "$scripts/slack-previews/example.json"
if [[ -n $(git ls-files -- ':(top,glob)**/slack-previews/**') ]]; then
  echo 'Remove committed Slack previews before pushing.' >&2
  exit 1
fi
node_version=$(node -p 'process.versions.node')
pnpm_version=$(pnpm --version)
jq -e --arg node "$node_version" --arg pnpm "$pnpm_version" '
  .engines.node == $node and .packageManager == ("pnpm@" + $pnpm) and
  (.devDependencies["@types/node"] | split(".")[0]) == ($node | split(".")[0])
' package.json >/dev/null || {
  echo "Match Node, @types/node and pnpm to the versions in package.json" >&2
  exit 1
}
pnpm audit --audit-level=moderate
pnpm install --frozen-lockfile --ignore-scripts
pnpm exec tsc -p "$scripts"
pnpm exec oxlint -c "$scripts/.oxlintrc.json" --deny-warnings "$scripts"/*.ts
pnpm exec oxfmt --config "$scripts/.oxfmtrc.json" --check "$scripts"/*.ts
node --test "$scripts"/*.test.ts
