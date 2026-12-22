#!/usr/bin/env bash
set -euo pipefail

umask 077
tmp=$(mktemp -d)
trap 'find "$tmp" -depth -delete' EXIT
sarif="$RUNNER_TEMP/gitleaks.sarif"
pages=refs/remotes/origin/gh-pages
if [[ $(git rev-parse --is-shallow-repository) != false ]] ||
  ! git show-ref -q --verify "$pages"; then
  echo "Fetch full history including origin/gh-pages before scanning" >&2
  exit 1
fi
commits=$(git rev-list --count --all)
echo "Scanning $commits commits across all refs including origin/gh-pages"

# Include removed and replaced charts. Use only Git object IDs, never paths from the archive.
git log --full-history -m --raw --no-renames --no-abbrev --format= "$pages" -- '*.tgz' |
  awk '$2 ~ /^100/ {print $4}' | sort -u >"$tmp/blobs"
mkdir "$tmp/charts"
budget=$((64 * 1024 * 1024))
while read -r blob; do
  # Gitleaks skips .tgz. Bound the expanded tar data and let it read members in memory.
  file="$tmp/charts/$blob.tar"
  if ! git cat-file blob "$blob" | gzip -dc 2>/dev/null | head -c "$((budget + 1))" >"$file"; then
    echo "Invalid or oversized Pages chart $blob" >&2
    exit 1
  fi
  size=$(wc -c <"$file")
  budget=$((budget - size))
  if ((budget < 0)) || ! tar -tf "$file" >/dev/null 2>&1; then
    echo "Invalid Pages chart $blob or 64 MiB scan budget exceeded" >&2
    exit 1
  fi
done <"$tmp/blobs"
test -s "$tmp/blobs" || {
  echo "No chart archives found on origin/gh-pages" >&2
  exit 1
}

scan() {
  local report=$1
  shift
  if ! gitleaks "$@" --no-banner --redact --exit-code 0 --log-level error \
    --report-format sarif --report-path "$tmp/$report.sarif" >"$tmp/log" 2>&1 ||
    [[ -s $tmp/log ]]; then
    echo "Gitleaks $report scan failed. Inspect privately before retrying." >&2
    exit 1
  fi
}
scan history git --log-opts=--all .
scan charts dir --max-archive-depth 1 "$tmp/charts"

# Even redacted SARIF contains raw commit messages, author details and archive member names.
jq -es '
  if length != 2 or any(.[]; .version != "2.1.0" or (.runs[0].results | type) != "array")
  then error("Missing Gitleaks report") else . end |
  def finding:
    .locations[0].physicalLocation as $location |
    .partialFingerprints.commitSha as $commit |
    (if $commit | test("^[a-f0-9]{40}$") then "history/" + $commit
     elif $commit == "" then
       $location.artifactLocation.uri |
       (capture("/(?<blob>[a-f0-9]{40})\\.tar!") // error("Invalid chart reference")) |
       "gh-pages/" + .blob + ".tgz"
     else error("Invalid commit reference")
     end) as $ref |
    {ruleId, message: {text: ("Potential secret in " + $ref)},
     locations: [{physicalLocation: {
       artifactLocation: {uri: $ref}, region: ($location.region | {startLine, startColumn})
     }}]} +
    (if $commit == "" then {} else {partialFingerprints: {commitSha: $commit}} end);
  {version: "2.1.0", runs: [{
    tool: {driver: {name: "gitleaks", rules: ([.[].runs[0].tool.driver.rules[] | {id}] | unique)}},
    results: [.[].runs[0].results[] | finding]
  }]}
' "$tmp/history.sarif" "$tmp/charts.sarif" >"$sarif"
count=$(jq -er '.runs[0].results | length' "$sarif")
printf 'count=%s\nsarif=%s\n' "$count" "$sarif" >>"$GITHUB_OUTPUT"
