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
    if [[ "$dir" != "$tmp/base" && ! $image =~ ^[^@]+@sha256:[a-f0-9]{64}$ ]]; then
      echo "Expected an immutable SHA-256 digest for $name: $image" >&2
      exit 2
    fi
    index=$((index + 1))
    report="$dir/image-$index.json"
    echo "Scanning $name ($image)"
    trivy image --image-src remote --scanners vuln --ignore-unfixed \
      --severity HIGH,CRITICAL --format json --output "$report" "$image"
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
    jq -r --arg name "$name" '
      .Results[].Vulnerabilities[]? |
      [$name, .PkgName, .VulnerabilityID, .Severity] | @tsv
    ' "$report" >>"$dir/findings.tsv"
  done <"$dir/containers.tsv"
  test "$index" -ge 4
  LC_ALL=C sort -u "$dir/findings.tsv" >"$dir/unique.tsv"
}

chart=${1:-.}
# Only source checkouts use comparison or reporting mode. Check every finding in archives.
if [[ -d $chart && -n ${SCAN_REPORT_DIR:-} ]]; then
  scan "$chart" "$SCAN_REPORT_DIR"
  exit 0
fi

# Compare the actual PR and base renders with the same vulnerability database.
# Tag builds have no baseline and must pass the full gate.
scan "$chart" "$tmp/head"
mkdir -p "$tmp/base"
touch "$tmp/base/unique.tsv"
if [[ -d $chart && -n ${SCAN_BASE_SHA:-} ]]; then
  [[ $SCAN_BASE_SHA =~ ^[a-f0-9]{40}$ ]]
  mkdir "$tmp/chart"
  git archive --format=tar "$SCAN_BASE_SHA" | tar -xf - -C "$tmp/chart"
  scan "$tmp/chart" "$tmp/base"
fi
LC_ALL=C comm -23 "$tmp/head/unique.tsv" "$tmp/base/unique.tsv" >"$tmp/blocking"
{
  echo '### Fixable high and critical image findings'
  echo "Total $(wc -l <"$tmp/head/unique.tsv"), blocking $(wc -l <"$tmp/blocking")"
  echo
  sed 's/^/    /' "$tmp/head/unique.tsv"
} >"$tmp/summary"
cat "$tmp/summary"
if [[ -n ${GITHUB_STEP_SUMMARY:-} ]]; then
  cat "$tmp/summary" >>"$GITHUB_STEP_SUMMARY"
fi
if [[ -s $tmp/blocking ]]; then
  while IFS=$'\t' read -r name package id severity; do
    echo "::error::$name has a fixable $severity finding in $package ($id)"
  done <"$tmp/blocking"
  exit 1
fi
