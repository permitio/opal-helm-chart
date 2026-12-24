#!/usr/bin/env bash
set -euo pipefail
set -E

# Status 0 = clean or report mode, 1 = findings, 2 = incomplete scan.
trap 'echo "Chart image scan failed at line $LINENO" >&2; exit 2' ERR
tmp=$(mktemp -d)
trap 'find "$tmp" -delete' EXIT

scan() {
  local chart=$1 dir=$2 image name report index=0
  mkdir -p "$dir"
  : >"$dir/findings.tsv"
  helm template opal "$chart" | yq -o=json '.' | jq -ers '
    [.. | objects | select(has("image")) | [.name, .image]] | unique |
    if (["opal-server","opal-client","pgsql","e2e"] - map(.[0])) != []
    then error("Missing an expected container in the default chart")
    else .[] | @tsv end
  ' >"$dir/containers.tsv"
  while IFS=$'\t' read -r name image; do
    if [[ ! $image =~ ^[^@]+@sha256:[a-f0-9]{64}$ ]]; then
      echo "Expected an immutable SHA-256 digest for $name: $image" >&2
      exit 2
    fi
    index=$((index + 1))
    report="$dir/image-$index.json"
    echo "Scanning $name ($image)"
    trivy image --image-src remote --scanners vuln --ignore-unfixed \
      --severity HIGH,CRITICAL --list-all-pkgs --format json --output "$report" "$image"
    # A missing result, mismatched artifact or partial finding cannot certify an image.
    jq -es --arg image "$image" '
      def text: type == "string" and length > 0;
      length == 1 and (.[0] |
        .ArtifactType == "container_image" and .ArtifactName == $image and
        (.Results | type == "array" and length > 0) and
        all(.Results[];
          (.Target | text) and
          (.Vulnerabilities == null or (.Vulnerabilities | type == "array")) and
          all(.Vulnerabilities[]?;
              (.PkgName | text) and (.VulnerabilityID | text) and
              (.InstalledVersion | text) and (.FixedVersion | text) and
              (.Severity == "HIGH" or .Severity == "CRITICAL"))))
    ' "$report" >/dev/null || {
      echo "Incomplete or mismatched Trivy report for $name" >&2
      exit 2
    }
  done <"$dir/containers.tsv"
  test "$index" -ge 4
}

chart=${1:-.}
expires=2027-02-06
dir=$tmp
# Weekly scans report every finding. Archives always enforce the full gate.
if [[ -d $chart && -n ${SCAN_REPORT_DIR:-} ]]; then
  dir=$SCAN_REPORT_DIR
fi
scan "$chart" "$dir"
today=$(date -u +%F)
[[ $today =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]
index=0
while IFS=$'\t' read -r name _; do
  index=$((index + 1))
  jq -r --arg name "$name" --arg today "$today" --arg expires "$expires" \
    -f .github/scripts/image-findings.jq "$dir/image-$index.json" >>"$dir/findings.tsv"
done <"$dir/containers.tsv"
awk -F '\t' '$6 != "accepted" || ++seen[$1] > 1' "$dir/findings.tsv" >"$tmp/blocking"
matched=$(awk -F '\t' '$6 != "blocking"' "$dir/findings.tsv" | wc -l)
{
  echo '### Fixable high and critical image findings'
  echo "Total $(wc -l <"$dir/findings.tsv"), blocking $(wc -l <"$tmp/blocking")"
  echo "PER-22014 · pip SBOM false positives expire $expires at 00:00 UTC"
  echo
  sed 's/^/    /' "$dir/findings.tsv"
} >"$tmp/summary"
cat "$tmp/summary"
if [[ -n ${GITHUB_STEP_SUMMARY:-} ]]; then
  cat "$tmp/summary" >>"$GITHUB_STEP_SUMMARY"
fi
if [[ $dir != "$tmp" ]]; then
  if [[ -n ${GITHUB_OUTPUT:-} ]]; then
    # The review is of two images. security.yml says in Slack when one no longer matches.
    echo "pip_unmatched=$((2 - matched))" >>"$GITHUB_OUTPUT"
  fi
  exit 0
fi
if [[ -s $tmp/blocking ]]; then
  while IFS=$'\t' read -r name package id severity _; do
    echo "::error::$name has a fixable $severity finding in $package ($id)"
  done <"$tmp/blocking"
  exit 1
fi
