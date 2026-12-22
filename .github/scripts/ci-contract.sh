#!/usr/bin/env bash
set -euo pipefail

# GitHub refuses npm update PRs that edit files under .github.
yq -o=json '.' .github/dependabot.yml | jq -e '
  [.updates[] | select(.["package-ecosystem"] == "npm") | .directory] == ["/"]
' >/dev/null || {
  echo "Point Dependabot npm updates at the repository root" >&2
  exit 1
}
for manifest in package.json pnpm-lock.yaml pnpm-workspace.yaml; do
  if [[ ! -f $manifest || -e .github/scripts/$manifest ]]; then
    echo "Keep $manifest at the repository root for Dependabot" >&2
    exit 1
  fi
done

# Post-merge notifications are downstream of CI, never a prerequisite.
yq -o=json '.' .github/workflows/master.yaml | jq -e '
  .on == {"pull_request":null,"push":{"branches":["master"]},"workflow_call":null} and
  .permissions == {} and
  .jobs.ci.name == "CI" and .jobs.ci.if == "always()" and
  (.jobs.ci.needs | sort) == (.jobs | del(.ci, .notify) | keys) and
  (.jobs.ci.needs | contains(["secret-scan","audit","chart","chart-scan","e2e",
                              "dependency-review"])) and
  (.jobs.e2e.strategy.matrix.scenario | sort) == ["install","upgrade"] and
  (.jobs["dependency-review"].steps | any(
    (.uses | startswith("actions/dependency-review-action@")) and
    .with["fail-on-severity"]=="high")) and
  all(.jobs[]; .["runs-on"] == "ubuntu-24.04" and
    .["timeout-minutes"] > 0 and .["timeout-minutes"] <= 30 and
    (.permissions == {} or .permissions == {"contents":"read"})) and
  all(.jobs[].steps[] | select(.uses);
    (.uses | test("@[0-9a-f]{40}$")) and
    ((.uses | startswith("actions/checkout@") | not) or .with["persist-credentials"] == false))
' >/dev/null || {
  echo "Check CI triggers, permissions, timeouts, action pins and required jobs" >&2
  exit 1
}
