#!/usr/bin/env bash
set -euo pipefail
export MSYS_NO_PATHCONV=1

helm test -n opal --logs --timeout 3m myopal

# Query the same OPA instance before and after a commit to the local policy repository.
kubectl -n opal port-forward service/myopal-opal-client 18181:8181 &
forward=$!
trap 'kill "$forward" 2>/dev/null || true' EXIT

await_policy() {
  local predicate=$1 deadline=$((SECONDS + 120))
  until curl --silent --show-error --fail --max-time 5 http://127.0.0.1:18181/v1/data |
    jq -e "$predicate" >/dev/null; do
    if ((SECONDS >= deadline)) || ! kill -0 "$forward"; then
      echo "OPA did not satisfy $predicate" >&2
      return 1
    fi
    sleep 2
  done
}

await_policy '(.result.users | length) == 3 and (.result | has("losers") | not)'
kubectl exec -n opal service/myopal-opal-server -- /opt/e2e/policy-repo-data/upd.sh
await_policy '(.result.losers | length) == 3 and (.result | has("users") | not)'
