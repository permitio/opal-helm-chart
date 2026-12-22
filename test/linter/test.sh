#!/usr/bin/env bash
set -euo pipefail

work=$(mktemp -d)
trap 'find "$work" -delete' EXIT

mkdir "$work/rendered"
render() {
  local name="$1"
  shift
  helm lint . --strict "$@"
  helm template opal . "$@" >"$work/render.yaml"
  # Keep all fields except the generated password. Canonicalize map and document order
  # so Helm 3 and 4 produce comparable results.
  yq -o=json '.' "$work/render.yaml" | jq -esS '
    if any(.[]; .kind == "Deployment") then
      sort_by(.kind, .metadata.name)[] |
      if .kind == "Secret" and .data.password then .data.password = "<generated>" else . end
    else error("Expected a Deployment") end
  ' | yq -p=json -o=yaml >"$work/rendered/$name.yaml"
  test -s "$work/rendered/$name.yaml"
}

render default
render client-only --set server=null --set client.serverUrl=http://example.com:7002
render server-only --set client=null
render external --set server.broadcastUri=redis://example.com --set server.broadcastPgsql=true
render postgres --set server.broadcastPgsql=true --set broadcastReplicas=2
render entries -f test/linter/values-entries.yaml

snapshots=test/linter/snapshots
if [[ ${UPDATE_SNAPSHOTS:-0} == 1 ]]; then
  mkdir -p "$snapshots"
  cp "$work/rendered"/*.yaml "$snapshots/"
else
  diff -ru "$snapshots" "$work/rendered"
fi
